#!/bin/bash
# ============================================================================
# 예약 조회 쿼리의 인덱스 전/후 실행 시간 측정
#
# 임시 MariaDB 컨테이너를 띄워 docs/schema.sql로 테이블을 만들고, 예약 데이터를 규모별로
# 채운 뒤 세 쿼리를 측정한다. 끝나면 컨테이너는 자동으로 삭제된다.
#   Q1  날짜별 이미 예약된 슬롯 조회 (selectReservedSlotNosByDate)  ← 인덱스 전/후 비교
#   Q2  내 예약 내역 조회             (selectReserveByMemId)
#   Q3  카테고리별 통계               (countReserveByCate)
#
# 필요한 것: Docker, bash (Windows는 Git Bash 또는 WSL)
# 실행:      bash docs/benchmark/index-benchmark.sh
#
# 해석할 때 주의
#  - 데이터는 가상이다. 정상 예약은 (날짜, 슬롯)당 1건이라 10년에 14,600건이 한계이므로,
#    그보다 큰 규모는 나머지를 취소('C') 건으로 채운 스트레스 조건이다.
#  - docs/schema.sql은 다시 만든 스키마다. 외래키가 있어 MEM_ID, CATEGORY_NO에는 인덱스가
#    자동으로 생긴다. 원본에 외래키가 없었다면 Q2, Q3 결과는 달라질 수 있다.
#  - 값은 쿼리당 5회 실행의 중앙값이고, 캐시가 데워진 상태의 로컬 측정이다.
#  - ANALYZE FORMAT=JSON에는 r_total_time_ms가 두 번 나온다. 첫 번째는 쿼리 준비(optimizer)
#    시간이고 실제 실행 시간은 두 번째다. 첫 번째를 읽으면 전체 스캔도 0.05ms로 나온다.
# ============================================================================
set -u
C=p1bench
SCHEMA="$(cd "$(dirname "$0")" && pwd)/../schema.sql"
trap 'docker rm -f $C >/dev/null 2>&1' EXIT

docker rm -f $C >/dev/null 2>&1
docker run -d --name $C -e MARIADB_ROOT_PASSWORD=bench -e MARIADB_DATABASE=bench mariadb:11.4 >/dev/null

# 초기화 중 서버가 한 번 재시작하므로 "ready for connections"가 2번 나올 때까지 기다린다
for i in $(seq 1 90); do
  n=$(docker logs $C 2>&1 | grep -c "ready for connections")
  [ "$n" -ge 2 ] && break
  sleep 2
done

sql() { docker exec -i $C mariadb -uroot -pbench bench -N -B -e "$1" 2>&1; }

docker exec -i $C mariadb -uroot -pbench bench < "$SCHEMA" || { echo "스키마 적재 실패"; exit 1; }
echo "server: $(sql 'SELECT VERSION()')"

sql "INSERT INTO MEMBER (MEM_ID, MEM_PW, MEM_NAME) SELECT CONCAT('u',seq),'pw','n' FROM seq_0_to_999;
     INSERT INTO CATEGORY (CATEGORY_NO, CATEGORY_NAME, PRODUCT_TYPE)
     VALUES (1,'a','냉방'),(2,'b','냉방'),(3,'c','냉방'),(4,'d','난방'),(5,'e','난방'),(6,'f','난방');"

Q1="SELECT SLOT_NO FROM RESERVE WHERE RESERVE_DATE='2025-06-15' AND RESERVE_STATUS != 'C'"
Q2="SELECT R.RESERVE_NO, R.MODEL_NAME, R.MEM_ID, R.TECHNICIAN_ID, R.CATEGORY_NO, C.CATEGORY_NAME, C.PRODUCT_TYPE, R.RESERVE_DATE, R.SLOT_NO, T.SLOT_START, T.SLOT_END, T.SLOT_LABEL, R.REGIST_DATE, R.SYMPTOM, R.RESERVE_STATUS, R.VISIT_ADDR, R.VISIT_ADDR_DETAIL FROM RESERVE R JOIN TIME_SLOT T ON R.SLOT_NO = T.SLOT_NO JOIN CATEGORY C ON R.CATEGORY_NO = C.CATEGORY_NO WHERE R.MEM_ID = 'u7' ORDER BY R.RESERVE_DATE ASC, R.SLOT_NO DESC"
Q3="SELECT COUNT(R.CATEGORY_NO) AS reserveCount, CATEGORY_NAME AS categoryName FROM RESERVE R RIGHT OUTER JOIN CATEGORY C ON R.CATEGORY_NO = C.CATEGORY_NO GROUP BY C.CATEGORY_NO ORDER BY reserveCount DESC"

# 5회 실행의 중앙값(ms). 두 번째 r_total_time_ms가 실제 실행 시간이다 (위 주의 참고)
timeit() {
  for k in 1 2 3 4 5; do
    sql "ANALYZE FORMAT=JSON $1" | grep -o '"r_total_time_ms": [0-9.e+-]*' | sed -n 2p | awk '{print $2}'
  done | sort -g | awk '{a[NR]=$1} END{printf "%.2f", a[int((NR+1)/2)]}'
}
plan() { sql "EXPLAIN $1" | awk -F'\t' '{printf "[%s type=%s key=%s rows=%s] ", $3, $4, $6, $9}'; }

for N in 15000 100000 1000000; do
  sql "SET SESSION foreign_key_checks=0; DELETE FROM RESERVE;" >/dev/null
  # 앞의 14,600건은 정상 예약(날짜·슬롯이 겹치지 않음), 나머지는 취소 건
  sql "SET SESSION foreign_key_checks=0;
    INSERT INTO RESERVE (MODEL_NAME, MEM_ID, TECHNICIAN_ID, CATEGORY_NO, RESERVE_DATE, SLOT_NO, SYMPTOM, RESERVE_STATUS, VISIT_ADDR, VISIT_ADDR_DETAIL)
    SELECT 'x', CONCAT('u', seq MOD 1000), 1, 1 + seq MOD 6,
      IF(seq < 14600, DATE_ADD('2016-01-01', INTERVAL (seq DIV 4) DAY), DATE_ADD('2016-01-01', INTERVAL (seq MOD 3650) DAY)),
      IF(seq < 14600, (seq MOD 4) + 1, ((seq DIV 3650) MOD 4) + 1),
      's', IF(seq < 14600, '9', 'C'), 'addr', 'detail'
    FROM seq_0_to_$((N-1));"
  sql "ANALYZE TABLE RESERVE;" >/dev/null
  echo
  echo "################ 총 $N 건 (정상 예약 $(sql 'SELECT COUNT(*) FROM RESERVE WHERE SLOT_KEY IS NOT NULL')건, 취소 $(sql "SELECT COUNT(*) FROM RESERVE WHERE RESERVE_STATUS='C'")건)"
  echo "[Q1 날짜 조회 | 인덱스 없음]    $(timeit "$Q1") ms | $(plan "$Q1")"
  sql "ALTER TABLE RESERVE ADD INDEX IX_RESERVE_DATE (RESERVE_DATE)" >/dev/null
  echo "[Q1 날짜 조회 | (RESERVE_DATE)] $(timeit "$Q1") ms | $(plan "$Q1")"
  sql "ALTER TABLE RESERVE DROP INDEX IX_RESERVE_DATE" >/dev/null
  sql "ALTER TABLE RESERVE ADD INDEX IX_RESERVE_DATE_COVER (RESERVE_DATE, RESERVE_STATUS, SLOT_NO)" >/dev/null
  echo "[Q1 날짜 조회 | 커버링 3열]     $(timeit "$Q1") ms | $(plan "$Q1")"
  sql "ALTER TABLE RESERVE DROP INDEX IX_RESERVE_DATE_COVER" >/dev/null
  echo "[Q2 내 예약 내역 | 현재 스키마]   $(timeit "$Q2") ms | $(plan "$Q2")"
  echo "[Q3 카테고리 통계 | 현재 스키마]  $(timeit "$Q3") ms | $(plan "$Q3")"
done
echo
echo "측정 끝 (컨테이너는 자동으로 삭제됩니다)"
