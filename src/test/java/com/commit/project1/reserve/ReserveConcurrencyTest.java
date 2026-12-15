package com.commit.project1.reserve;

import com.commit.project1.reserve.dto.ReserveDTO;
import com.commit.project1.reserve.service.ReserveService;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.dao.DataIntegrityViolationException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.testcontainers.containers.wait.strategy.Wait;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.mariadb.MariaDBContainer;
import org.testcontainers.utility.MountableFile;

import java.time.LocalDate;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.Callable;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * 동시 예약 방지 검증 (실제 MariaDB 컨테이너 사용)
 *
 * 중복 판단을 맡은 것은 자바 if 문이 아니라 RESERVE.SLOT_KEY 가상 컬럼의 유니크 인덱스다.
 * 그래서 H2 같은 메모리 DB가 아니라 MariaDB로 확인한다. 컨테이너는 docs/schema.sql로 테이블을 만든다.
 * 실행하려면 Docker가 켜져 있어야 한다:  ./gradlew test --tests "*ReserveConcurrencyTest"
 */
@SpringBootTest
@Testcontainers
class ReserveConcurrencyTest {

  private static final int REQUESTS = 10;
  private static final long SLOT_NO = 1L;
  private static final String MEM_ID = "test_user";

  @Container
  static final MariaDBContainer MARIADB = new MariaDBContainer("mariadb:11.4")
      .withDatabaseName("project-1")
      .withCopyFileToContainer(
          MountableFile.forHostPath("docs/schema.sql"),
          "/docker-entrypoint-initdb.d/01-schema.sql")
      .waitingFor(Wait.forLogMessage(".*ready for connections.*\\s", 2));

  @DynamicPropertySource
  static void datasource(DynamicPropertyRegistry registry) {
    registry.add("spring.datasource.url", MARIADB::getJdbcUrl);
    registry.add("spring.datasource.username", MARIADB::getUsername);
    registry.add("spring.datasource.password", MARIADB::getPassword);
    // 컨테이너 URL은 jdbc:mariadb: 형태라서 쿼리 로그용 드라이버(log4jdbc) 대신 기본 드라이버를 쓴다
    registry.add("spring.datasource.driverClassName", () -> "org.mariadb.jdbc.Driver");
  }

  @Autowired
  ReserveService reserveService;

  @Autowired
  JdbcTemplate jdbc;

  private LocalDate reserveDate;

  @BeforeEach
  void setUp() {
    jdbc.update("DELETE FROM REVIEW");
    jdbc.update("DELETE FROM RESERVE");
    jdbc.update("DELETE FROM MEMBER WHERE MEM_ID = ?", MEM_ID);
    jdbc.update("DELETE FROM CATEGORY");
    jdbc.update("INSERT INTO MEMBER (MEM_ID, MEM_PW, MEM_NAME) VALUES (?, 'pw', '테스트')", MEM_ID);
    jdbc.update("INSERT INTO CATEGORY (CATEGORY_NO, CATEGORY_NAME, PRODUCT_TYPE) VALUES (1, '벽걸이 에어컨', '냉방')");
    // 서버 검증이 "내일 이후"만 허용하므로, 테스트도 항상 미래 날짜를 쓴다
    reserveDate = LocalDate.now().plusDays(3);
  }

  @Test
  void 같은_날짜_같은_시간에_동시에_10건을_보내면_1건만_저장된다() throws Exception {
    ExecutorService pool = Executors.newFixedThreadPool(REQUESTS);
    CountDownLatch ready = new CountDownLatch(REQUESTS);
    CountDownLatch start = new CountDownLatch(1);

    List<Future<Boolean>> results = new ArrayList<>();
    for (int i = 0; i < REQUESTS; i++) {
      Callable<Boolean> task = () -> {
        ready.countDown();
        start.await();                       // 모든 스레드가 준비될 때까지 기다렸다가 한꺼번에 출발
        try {
          reserveService.saveReserve(newReserve());
          return true;                       // 저장 성공
        } catch (DataIntegrityViolationException e) {
          return false;                      // DB 유니크 제약이 막음 (컨트롤러가 "이미 예약된 시간입니다"로 바꾸는 예외)
        }
      };
      results.add(pool.submit(task));
    }

    assertThat(ready.await(10, TimeUnit.SECONDS)).isTrue();
    start.countDown();

    int success = 0;
    int blocked = 0;
    for (Future<Boolean> f : results) {
      if (f.get(30, TimeUnit.SECONDS)) {
        success++;
      } else {
        blocked++;
      }
    }
    pool.shutdown();

    assertThat(success).as("저장에 성공한 요청").isEqualTo(1);
    assertThat(blocked).as("DB 제약으로 거절된 요청").isEqualTo(REQUESTS - 1);
    assertThat(countActiveReservations()).as("DB에 저장된 예약").isEqualTo(1);
  }

  @Test
  void 취소한_시간대는_다시_예약할_수_있다() {
    reserveService.saveReserve(newReserve());
    Long firstNo = jdbc.queryForObject("SELECT RESERVE_NO FROM RESERVE", Long.class);

    ReserveDTO cancel = new ReserveDTO();
    cancel.setReserveNo(firstNo);
    cancel.setReserveStatus("C");
    reserveService.updateReserveStatus(cancel);   // 취소되면 SLOT_KEY가 NULL이 되어 유니크 검사에서 빠진다

    reserveService.saveReserve(newReserve());      // 같은 날짜·슬롯 재예약: 예외 없이 저장돼야 한다

    assertThat(countActiveReservations()).isEqualTo(1);
    Integer total = jdbc.queryForObject("SELECT COUNT(*) FROM RESERVE", Integer.class);
    assertThat(total).as("취소 1건 + 재예약 1건").isEqualTo(2);
  }

  private ReserveDTO newReserve() {
    ReserveDTO dto = new ReserveDTO();
    dto.setMemId(MEM_ID);
    dto.setCategoryNo(1L);
    dto.setReserveDate(reserveDate);
    dto.setSlotNo(SLOT_NO);
    dto.setSymptom("동시 예약 테스트");
    dto.setReserveStatus("0");
    dto.setTechnicianId(1L);
    dto.setVisitAddr("울산");
    dto.setVisitAddrDetail("테스트");
    return dto;
  }

  private int countActiveReservations() {
    Integer count = jdbc.queryForObject(
        "SELECT COUNT(*) FROM RESERVE WHERE RESERVE_DATE = ? AND SLOT_NO = ? AND RESERVE_STATUS <> 'C'",
        Integer.class, java.sql.Date.valueOf(reserveDate), SLOT_NO);
    return count == null ? 0 : count;
  }
}
