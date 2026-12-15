-- ============================================================================
-- 냉·난방 AS 실시간 예약 (project1) 스키마
--
-- ※ 이 파일은 팀의 원본 DDL이 아니라, 아래 자료를 근거로 다시 만든 스키마입니다.
--   - 테이블·컬럼 이름: src/main/resources/mapper/*.xml, 각 DTO 클래스
--   - 예약 DB 설계(12개 → 4개 테이블)와 SLOT_KEY 가상 컬럼: 설계 기록
--   - VARCHAR 길이, 기본값, 제약 이름: 코드에 없어서 새로 정한 값 ([추정] 표시)
--   원본 DB와 길이나 기본값이 다를 수 있습니다.
--
-- 사용법:  CREATE DATABASE `project-1` DEFAULT CHARACTER SET utf8mb4;
--          USE `project-1`;  이후 이 파일 실행 (MariaDB 10.2 이상)
-- ============================================================================

-- 회원 (고객과 관리자를 mem_role 컬럼 하나로 구분)
CREATE TABLE MEMBER (
  MEM_ID       VARCHAR(30)  NOT NULL,                        -- [추정] 길이
  MEM_PW       VARCHAR(100) NOT NULL,                        -- [추정] 길이
  MEM_NAME     VARCHAR(50)  NOT NULL,                        -- [추정] 길이
  MEM_ROLE     VARCHAR(10)  NOT NULL DEFAULT 'USER',         -- 'USER' / 'ADMIN'
  TEL          VARCHAR(20)  NULL,                            -- [추정] 길이
  ADDR         VARCHAR(200) NULL,                            -- [추정] 길이
  ADDR_DETAIL  VARCHAR(200) NULL,                            -- [추정] 길이
  MEM_STATUS   VARCHAR(10)  NULL,                            -- [추정] 값의 종류는 코드에서 확인하지 못함
  REGIST_DATE  DATE         NOT NULL DEFAULT (CURRENT_DATE), -- [추정] 기본값
  PRIMARY KEY (MEM_ID)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

-- AS 품목 (예: 벽걸이 에어컨, 가스보일러)
CREATE TABLE CATEGORY (
  CATEGORY_NO    BIGINT      NOT NULL AUTO_INCREMENT,
  CATEGORY_NAME  VARCHAR(50) NOT NULL,                       -- [추정] 길이
  PRODUCT_TYPE   VARCHAR(10) NOT NULL,                       -- '냉방' / '난방'
  PRIMARY KEY (CATEGORY_NO)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

-- 하루 4개의 고정 방문 시간대 (기사별 분 단위 일정 대신 2시간 단위 고정 슬롯)
CREATE TABLE TIME_SLOT (
  SLOT_NO     BIGINT      NOT NULL,                          -- 1~4
  SLOT_START  TIME        NOT NULL,
  SLOT_END    TIME        NOT NULL,
  SLOT_LABEL  VARCHAR(20) NOT NULL,                          -- 화면 표시용. [추정] 길이
  PRIMARY KEY (SLOT_NO)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

-- 시간대 4행 (설계 기록 기준: 10~12시, 13~15시, 15~17시, 17~19시)
INSERT INTO TIME_SLOT (SLOT_NO, SLOT_START, SLOT_END, SLOT_LABEL) VALUES
  (1, '10:00:00', '12:00:00', '10:00~12:00'),
  (2, '13:00:00', '15:00:00', '13:00~15:00'),
  (3, '15:00:00', '17:00:00', '15:00~17:00'),
  (4, '17:00:00', '19:00:00', '17:00~19:00');

-- 예약 (예약 1건 = 방문 1건. 헤더/상세를 나누지 않고 한 행으로 둠)
CREATE TABLE RESERVE (
  RESERVE_NO         BIGINT       NOT NULL AUTO_INCREMENT,
  MODEL_NAME         VARCHAR(100) NOT NULL,                  -- [추정] 길이. NOT NULL은 ReserveService 주석 기준
  MEM_ID             VARCHAR(30)  NOT NULL,
  TECHNICIAN_ID      BIGINT       NULL,                      -- 기사 테이블이 없어 임시 번호를 저장
  CATEGORY_NO        BIGINT       NOT NULL,
  RESERVE_DATE       DATE         NOT NULL,                  -- 방문 예약일
  SLOT_NO            BIGINT       NOT NULL,
  REGIST_DATE        DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  SYMPTOM            VARCHAR(500) NULL,                      -- [추정] 길이
  RESERVE_STATUS     VARCHAR(1)   NOT NULL DEFAULT '0',      -- 0:접수 1:배정 9:완료 C:취소
  VISIT_ADDR         VARCHAR(200) NULL,                      -- [추정] 길이
  VISIT_ADDR_DETAIL  VARCHAR(200) NULL,                      -- [추정] 길이

  -- 동시 예약 방지: 취소('C')가 아닌 예약만 "날짜-슬롯" 키를 만들고, 취소 건은 NULL.
  -- 유니크 인덱스는 NULL끼리 중복으로 보지 않으므로, 취소된 시간대는 다시 예약할 수 있음.
  SLOT_KEY VARCHAR(30) AS (
    IF(RESERVE_STATUS <> 'C', CONCAT(RESERVE_DATE, '-', SLOT_NO), NULL)
  ) VIRTUAL,

  PRIMARY KEY (RESERVE_NO),
  UNIQUE KEY UX_RESERVE_SLOT (SLOT_KEY),
  CONSTRAINT FK_RESERVE_MEMBER   FOREIGN KEY (MEM_ID)      REFERENCES MEMBER (MEM_ID),
  CONSTRAINT FK_RESERVE_CATEGORY FOREIGN KEY (CATEGORY_NO) REFERENCES CATEGORY (CATEGORY_NO),
  CONSTRAINT FK_RESERVE_SLOT     FOREIGN KEY (SLOT_NO)     REFERENCES TIME_SLOT (SLOT_NO)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

-- 리뷰
CREATE TABLE REVIEW (
  REVIEW_NO    BIGINT        NOT NULL AUTO_INCREMENT,
  RATING       BIGINT        NOT NULL,                       -- 별점 (통계 쿼리가 5, 4, 3 이하로 집계)
  CONTENT      VARCHAR(1000) NULL,                           -- [추정] 길이
  RESERVE_NO   BIGINT        NOT NULL,
  REVIEW_DATE  DATE          NOT NULL DEFAULT (CURRENT_DATE),-- [추정] 기본값
  PRIMARY KEY (REVIEW_NO),
  CONSTRAINT FK_REVIEW_RESERVE FOREIGN KEY (RESERVE_NO) REFERENCES RESERVE (RESERVE_NO)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
