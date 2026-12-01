# Oracle 排查參考

排查 Oracle 慢 SQL、判讀執行計畫或評估是否補索引時載入本檔。撰寫查詢的規則見 `sql-query` SKILL.md「Oracle 專屬語法」。本檔的查詢屬診斷查詢，不受共通規範「禁止 `SELECT *`」與逗號前置格式約束。

## 資料來源與授權

| 檢視 | 內容 | 資料存活範圍 | 需 Diagnostics Pack |
| --- | --- | --- | --- |
| `V$SESSION` | 目前每條 session 與即時狀態（STATUS、等待事件、目前 SQL_ID） | 連線存在期間，斷線即消失 | 否 |
| `V$SQL` | Shared Pool 快取的 SQL 文字與執行統計，一個 child cursor 一列 | Cursor 留在 Shared Pool 期間，age out 即消失 | 否 |
| `V$SQLAREA` | `V$SQL` 依 `SQL_ID` 彙總，一句一列，另有 `VERSION_COUNT` | 同 `V$SQL` | 否 |
| `V$SQL_SHARED_CURSOR` | 每個 child cursor 無法共用的原因 | 同 `V$SQL` | 否 |
| `V$ACTIVE_SESSION_HISTORY`（ASH） | 每秒取樣的 Active Session 活動 | 近期，記憶體環形緩衝，重啟即失 | 是 |
| `DBA_HIST_ACTIVE_SESS_HISTORY`（AWR） | ASH 取樣持久化 | 預設約 8 天，重啟仍在 | 是 |

- `V$` 開頭的動態效能檢視有些讀記憶體、有些讀磁碟。上表的 `V$SESSION`、`V$SQL` 與 ASH 讀的是 SGA 記憶體，資料庫重啟後清空；`DBA_HIST_` 是定期寫到 `SYSAUX` 的歷史快照，AWR 預設每小時一張快照，系統當下卡死時快照可能尚未產生。排查正在發生的問題使用 `V$`。
- RAC 環境的連線可能落在其他執行個體，改查 `GV$SESSION`、`GV$SQL` 等 `GV$` 檢視，以 `INST_ID` 區分執行個體。
- `V$SESSION`、`V$SQL` 是 public synonym，對應 `SYS` 底下多一個底線的 `V_$` 檢視。一般帳號預設沒有存取權，授權方式擇一：
  - `GRANT SELECT_CATALOG_ROLE TO <username>;`，一次給予資料字典與所有 `V$` 檢視。
  - `GRANT SELECT ON SYS.V_$SESSION TO <username>;`，只放行單一檢視。授權對象必須寫帶底線的 `SYS.V_$*`，寫 `V$SESSION` 會因為那只是 synonym 而報 `ORA-02030`。
- ASH 與 AWR 屬 Oracle Diagnostics Pack。Enterprise Edition 須另外購買授權；Free 版的授權已內含此 Pack，其他版本與雲端部署依 [Oracle Database Licensing Information](https://docs.oracle.com/en/database/oracle/oracle-database/26/dblic/Licensing-Information.html)。`control_management_pack_access` 設為 `DIAGNOSTIC` 或 `DIAGNOSTIC+TUNING` 時就查得到資料，只代表功能在資料庫層開著，不代表環境有授權；未確認授權前不查詢這兩類檢視。
  - 所有 `DBA_HIST_` 檢視都屬 Diagnostics Pack，只有 `DBA_HIST_SNAPSHOT`、`DBA_HIST_DATABASE_INSTANCE`、`DBA_HIST_SNAP_ERROR`、`DBA_HIST_SEG_STAT`、`DBA_HIST_SEG_STAT_OBJ`、`DBA_HIST_UNDOSTAT` 免授權，且對 SQL 級排查幫助不大。
  - `$ORACLE_HOME/rdbms/admin/` 底下的 `awrrpt.sql`、`ashrpt.sql`、`addmrpt.sql` 等報表腳本同屬此 Pack。

## 找出有問題的 SQL

### 正在執行的 SQL

```sql
SELECT
    s.SID,
    s.SERIAL#,           -- 與 SID 合起來唯一識別一條 session
    s.USERNAME,
    s.STATUS,            -- ACTIVE = 此刻正在執行呼叫
    s.STATE,             -- WAITING = 目前正卡在等待
    s.EVENT,
    s.WAIT_CLASS,
    s.WAIT_TIME_MICRO,   -- STATE 為 WAITING 時是這個等待已等多久（微秒）
    s.LAST_CALL_ET,      -- STATUS 為 ACTIVE 時，這個呼叫已執行的秒數
    s.SQL_ID,
    q.SQL_TEXT           -- 可能因 age out 而為空
FROM V$SESSION s
LEFT JOIN V$SQL q
    ON q.SQL_ID = s.SQL_ID
    AND q.CHILD_NUMBER = s.SQL_CHILD_NUMBER
WHERE s.STATUS = 'ACTIVE'
    AND (s.STATE <> 'WAITING' OR s.WAIT_CLASS <> 'Idle')   -- 非等待狀態時 WAIT_CLASS 是上一次等待
    AND s.USERNAME IS NOT NULL
ORDER BY s.LAST_CALL_ET DESC;
```

- 以 `LEFT JOIN` 接 `V$SQL`，SQL 被 age out 時 `SQL_TEXT` 變空，session 那列仍保留。
- join 條件同時用 `SQL_ID` 與 `CHILD_NUMBER`，一個 `SQL_ID` 底下可能有多個 child cursor。
- 呼叫已執行多久看 `LAST_CALL_ET`；卡在什麼等待、等了多久，先確認 `STATE` 為 `WAITING`，再看 `EVENT` 與 `WAIT_TIME_MICRO`。不用 `SECONDS_IN_WAIT` 排序，它的語意隨 `STATE` 變動，且已被標為 deprecated。
- `V$SESSION` 每條連線只留目前的 `SQL_ID` 與上一句的 `PREV_SQL_ID`，事後回頭找慢 SQL 改查 `V$SQL`。

### 最近執行過的 SQL

SQL 跑完後、age out 之前都留在 `V$SQL`，依成本排序挑出高成本的 SQL：

```sql
SELECT
    q.SQL_ID,
    q.CHILD_NUMBER,
    q.EXECUTIONS,
    ROUND(q.ELAPSED_TIME / 1000000, 3) AS TOTAL_SECONDS,
    ROUND(q.ELAPSED_TIME / NULLIF(q.EXECUTIONS, 0) / 1000000, 3) AS AVG_SECONDS,
    q.BUFFER_GETS,
    q.DISK_READS,
    q.ROWS_PROCESSED,
    q.LAST_ACTIVE_TIME,
    q.SQL_TEXT
FROM V$SQL q
WHERE q.LAST_ACTIVE_TIME >= SYSDATE - (10 / 1440)   -- 最近 10 分鐘
    AND q.EXECUTIONS > 0
    -- 排除這條查詢自己：AND UPPER(q.SQL_TEXT) NOT LIKE '%FROM V$SQL%'
ORDER BY q.ELAPSED_TIME DESC
FETCH FIRST 20 ROWS ONLY;
```

| 排序或條件 | 回答的問題 |
| --- | --- |
| `ELAPSED_TIME DESC` | 累計最耗時的 SQL |
| `ELAPSED_TIME / EXECUTIONS` | 單次平均最慢的 SQL；`ELAPSED_TIME` 是 parse、執行與 fetch 的累計資料庫時間，平行執行時含協調者與各 worker 的時間，可能大於實際經過時間 |
| `BUFFER_GETS DESC` | 邏輯讀取最多，常是掃太多資料 |
| `EXECUTIONS DESC` | 被呼叫最多次，抓 N+1 |
| `LAST_ACTIVE_TIME` | 篩選最近跑過的，不是成本指標 |

- `FETCH FIRST` 的版本門檻見 `references/oracle.md`。
- `SQL_TEXT` 只存前 1,000 個字元。以表名等關鍵字篩選時，關鍵字可能落在 1,000 字元之後，改對 CLOB 型別的 `SQL_FULLTEXT` 比對，例如 `DBMS_LOB.INSTR(UPPER(q.SQL_FULLTEXT), 'ORDERS') > 0`。
- 判斷 SQL 成本看 `BUFFER_GETS`（邏輯讀取），它反映 SQL 實際碰了多少資料塊，不受快取冷熱影響。`DISK_READS`（實體讀取）高而 `BUFFER_GETS` 不高時，成因可能是冷快取，也可能是 direct path read（直接讀進 PGA，快取變暖也不會下降），以重跑一次、執行計畫或等待事件確認是哪一種。
- `BUFFER_GETS` 高不一定有問題，回傳資料多時讀得多是正常的。把每次讀取的資料塊數（`BUFFER_GETS / EXECUTIONS`）與每次回傳筆數（`ROWS_PROCESSED / EXECUTIONS`）一起看，兩者相近時是資料量大；每回傳一筆要讀很多資料塊，甚至每次讀取超過整張表的 `BLOCKS` 時，計畫多半在重複讀同一批資料，依「筆數與讀取量」從執行計畫找出是哪一步。

### 找出 N+1

字面值不同的 SQL 會散成不同的 `SQL_ID`，`V$SQLAREA` 的 `EXECUTIONS` 只抓得到有綁變數的 N+1。以 `FORCE_MATCHING_SIGNATURE` 分組可同時抓兩種，它把字面值當成 bind 變數處理後才計算簽章，只差在字面值的 SQL 會得到相同的值：

```sql
SELECT
    q.FORCE_MATCHING_SIGNATURE,
    COUNT(DISTINCT q.SQL_ID) AS VARIANT_COUNT,
    SUM(q.EXECUTIONS) AS TOTAL_EXEC,
    MAX(q.SQL_TEXT) AS SAMPLE_SQL
FROM V$SQL q
WHERE q.FORCE_MATCHING_SIGNATURE <> 0          -- 排除沒有簽章的列
GROUP BY q.FORCE_MATCHING_SIGNATURE
HAVING SUM(q.EXECUTIONS) > 10000               -- 門檻依系統調整
ORDER BY TOTAL_EXEC DESC;
```

- `VARIANT_COUNT = 1` 且 `TOTAL_EXEC` 很高：有綁變數的同一句被大量執行。
- `VARIANT_COUNT` 很大：同一邏輯查詢以字面值散成大量 `SQL_ID`，每個字面值都要 hard parse，額外拖累 Shared Pool。

### VERSION_COUNT 偏高

`V$SQLAREA.VERSION_COUNT` 是同一 `SQL_ID` 的 child cursor 數。

- 良性成因為 Adaptive Cursor Sharing。條件欄位資料傾斜時，Oracle 為選擇率差很多的 bind 值各生一個 child、配不同計畫，通常只多幾個。可從 `V$SQL` 的 `IS_BIND_SENSITIVE` 與 `IS_BIND_AWARE` 確認。
- 不良成因為 bind 型別或長度不一致、optimizer 環境或 schema 物件不同，導致 child 一直無法共用。
- 查 `V$SQL_SHARED_CURSOR` 看每個 child 哪個 mismatch 欄位為 `Y`，判斷是哪一種。

## 取得實際執行計畫

只產生預估計畫的 Explain Plan 全是 Optimizer 的估計值；判斷索引需要實際撈回筆數與實際讀取的資料塊，以 `GATHER_PLAN_STATISTICS` 執行一次再印出計畫：

```sql
SELECT /*+ GATHER_PLAN_STATISTICS */
    o.ORDER_ID,
    o.STATUS
FROM ORDERS o
WHERE o.ORDER_DATE >= :start_date
    AND o.ORDER_DATE < :end_date;

SELECT *
FROM TABLE(DBMS_XPLAN.DISPLAY_CURSOR(FORMAT => 'ALLSTATS LAST'));
```

- `DISPLAY_CURSOR` 未指定 `SQL_ID` 時，抓的是這條 session 最後執行的 SQL。在 SQL Developer 中兩句間隔太久，會抓到工具自己的內部查詢並顯示「basic plan statistics not available」。兩句以 Run Script 一起送出，或先查出目標的 `SQL_ID` 與 `CHILD_NUMBER`，改呼叫 `DISPLAY_CURSOR('<sql_id>', <child_number>, 'ALLSTATS LAST')`。
- 第二個參數是 child number，未傳時預設為 `0`，只顯示 child 0；目標執行用的是其他 child 時須傳入 `V$SQL.CHILD_NUMBER` 的值。傳 `NULL` 會列出該 `SQL_ID` 底下所有 child。

## 解讀執行計畫

### 讀取順序

- 計畫以 `Operation` 的縮排表示上下層，每一列都是上方最近一列縮排較少的操作的子節點。
- 資料由子節點產生，往上交給父節點；父節點依需要向子節點要資料，不一定等子節點全部做完。同一層的子節點通常由上往下開始。
- `NESTED LOOPS` 從第一個子節點逐筆取資料，每取一筆就執行一次第二個子節點，執行次數看該步驟的 `Starts`。
- `FILTER` 這類操作會決定子節點是否執行，例如先檢查 bind 值條件，不成立就不執行底下的掃描。

### 取資料方式

| Operation | 讀法 | 常見的出現時機 |
| --- | --- | --- |
| `TABLE ACCESS FULL` | 讀整張表 | 沒有可用索引，或需要大部分資料塊。大表只撈少量資料卻出現它是可疑點；資料量很少時不一定比較貴 |
| `INDEX UNIQUE SCAN` | 在唯一索引上定位，最多一筆 | 唯一索引的所有欄位都是等值條件 |
| `INDEX RANGE SCAN` | 定位範圍起點後依索引順序往下讀 | 條件用到索引前面的欄位。條件命中的資料佔比太高時，走了索引一樣很慢 |
| `INDEX SKIP SCAN` | 依第一個欄位的每個值分段，逐段定位 | 條件沒用到第一個欄位，且第一個欄位的值很少 |
| `INDEX FULL SCAN` | 依索引順序讀完整個索引 | 需要依索引順序的結果，例如 `ORDER BY` 與索引一致而省掉排序 |
| `INDEX FAST FULL SCAN` | 不照順序讀完整個索引，不回表 | 查詢需要的欄位都在索引裡，且 `NOT NULL` 限制或查詢條件保證不需要索引鍵全為 NULL 的列 |
| `TABLE ACCESS BY INDEX ROWID` | 用索引找到的 ROWID 回表取其他欄位，即回表 | 接在索引存取之後。帶 `BATCHED` 時先取得多個 ROWID，再依資料塊順序回表 |

### 筆數與讀取量

- `E-Rows` 是預估筆數，`A-Rows` 是實際輸出筆數，只有實際執行統計才有 `A-Rows`。兩者差距很大時，先懷疑統計資訊過期，依「統計資訊過期」確認。

- `Buffers` 可反推表的規模。資料塊預設 8 KB，一列 100 bytes 的窄表一塊約裝幾十列。估計 50 萬列而全表掃描的 `Buffers` 只有 8，代表表其實很小，只是統計還停在舊值。
- 估計失準的其他成因還有資料分佈不均、欄位相關性、Bind Peeking 與條件套了函式或運算式。Bind Peeking 是 hard parse 時依第一次傳入的 bind 值建計畫，與 SQL Server 的 Parameter Sniffing 同源。一連串 `E-Rows` 都是 1 時，Optimizer 可能因此選錯 JOIN 方向。
- `A-Time` 與 `Buffers` 都很小時，即使看到 `TABLE ACCESS FULL` 也不需要加索引，以實際成本為準。
- 某一步的 `Buffers` 超過該表整張的資料塊數，或 `Starts` 很大且每次都讀一大段，代表重複讀同一批資料。索引存取那一步的 Predicate 只有索引第一欄在 `access`、其餘條件落在 `filter` 時，通常是後面的欄位用不上，常見成因見「JOIN 條件的運算式方向」。

## 統計資訊過期

### 比對統計與實際大小

```sql
SELECT
    t.TABLE_NAME,
    t.NUM_ROWS,                                     -- 統計記錄的筆數
    t.BLOCKS,                                       -- 統計記錄的資料塊數
    ROUND(s.BYTES / 1024 / 1024, 1) AS SEGMENT_MB,  -- 實際配置的空間
    t.LAST_ANALYZED
FROM DBA_TABLES t
LEFT JOIN DBA_SEGMENTS s
    ON s.OWNER = t.OWNER
    AND s.SEGMENT_NAME = t.TABLE_NAME
    AND s.SEGMENT_TYPE = 'TABLE'
WHERE t.OWNER = 'APP'
    AND t.TABLE_NAME = 'ORDERS';
```

- 沒有 DBA 權限時改查 `USER_TABLES` 與 `USER_SEGMENTS`。
- `BLOCKS` 乘上資料塊大小（預設 8 KB，表空間可能不同）是統計當時用到的空間，`SEGMENT_MB` 是實際配置的空間。新增大量資料後未重收統計，兩者會差好幾倍，以下節的 `STALE_STATS` 確認。
- 刪除資料或 `TRUNCATE` 無法用這個比對發現。刪除後重收統計只有 `NUM_ROWS` 更新，`BLOCKS` 與 `SEGMENT_MB` 不會變小；`TRUNCATE` 在重收前只有 `SEGMENT_MB` 變小，`TRUNCATE ... REUSE STORAGE` 則保留配置空間。這類情況改看 `DBA_TAB_MODIFICATIONS` 的異動筆數與 `TRUNCATED` 欄位。

### 統計沒有自動更新的原因

自動收集統計的工作在維護時段處理沒有統計或統計過期的物件，預設平日 22:00 起 4 小時、週末 06:00 起 20 小時。過期門檻是 `STALE_PERCENT`，上次收集後異動的資料列比例超過它才算過期，預設 10%。`LAST_ANALYZED` 停在很久以前時，依下列順序查，命中即停止：

1. `STATTYPE_LOCKED` 有值（`DATA`、`CACHE`、`ALL`）：統計被 `DBMS_STATS.LOCK_TABLE_STATS` 或 `LOCK_SCHEMA_STATS` 鎖定。`GATHER_SCHEMA_STATS` 這類一次處理多個物件的程序會跳過它，`GATHER_TABLE_STATS` 會報 `ORA-20005`。鎖定是刻意的操作，解鎖或收集前先向使用者確認鎖定的用意；確認可收集後，`GATHER_TABLE_STATS` 加 `force => TRUE` 可在不解鎖的情況下收集。
2. `STALE_STATS` 不是 `YES`：Oracle 尚未判定過期，確認 `STALE_PERCENT` 是否被調高。
3. `DBA_AUTOTASK_CLIENT` 中 `auto optimizer stats collection` 的 `STATUS` 不是 `ENABLED`：自動收集被關閉。
4. `DBA_AUTOTASK_JOB_HISTORY` 顯示每次都跑到時段結束：維護時段內輪不到這張表，常見於大表。

```sql
SELECT
    s.TABLE_NAME,
    s.LAST_ANALYZED,
    s.STATTYPE_LOCKED,   -- 有值代表統計被鎖定
    s.STALE_STATS,       -- YES 代表統計已過期
    m.INSERTS,           -- 上次收集後的異動筆數，約略值
    m.UPDATES,
    m.DELETES,
    m.TRUNCATED,
    DBMS_STATS.GET_PREFS('STALE_PERCENT', s.OWNER, s.TABLE_NAME) AS STALE_PERCENT
FROM DBA_TAB_STATISTICS s
LEFT JOIN DBA_TAB_MODIFICATIONS m
    ON m.TABLE_OWNER = s.OWNER
    AND m.TABLE_NAME = s.TABLE_NAME
    AND m.PARTITION_NAME IS NULL
WHERE s.OWNER = 'APP'
    AND s.TABLE_NAME = 'ORDERS'
    AND s.PARTITION_NAME IS NULL;   -- 只看整張表

SELECT c.CLIENT_NAME, c.STATUS
FROM DBA_AUTOTASK_CLIENT c
WHERE c.CLIENT_NAME = 'auto optimizer stats collection';

SELECT h.WINDOW_NAME, h.JOB_START_TIME, h.JOB_DURATION, h.JOB_STATUS
FROM DBA_AUTOTASK_JOB_HISTORY h
WHERE h.CLIENT_NAME = 'auto optimizer stats collection'
ORDER BY h.JOB_START_TIME DESC
FETCH FIRST 14 ROWS ONLY;
```

統計過期只代表計畫可能不符合現況，是否有效能問題仍以實際計畫與讀取量判定。確認過期且沒有鎖定後，重新收集：

```sql
EXEC DBMS_STATS.GATHER_TABLE_STATS(ownname => 'APP', tabname => 'ORDERS');
```

## 判斷是否補索引

依序回答下列問題，不因看到全表掃描就加索引：

1. 表上是否已有可用的索引？列出現有索引與欄位順序，見「列出現有索引」。已有可用索引卻沒被用上時，問題在查詢寫法，補新索引沒用，依第 4 至 6 項檢查。
2. 條件欄位過濾掉的資料夠多嗎？估算方式見「估算選擇率」。命中筆數相對全表很小時，索引才有意義；撈出一大半資料時，Optimizer 多半會判斷全表掃描較划算。
3. 計畫已經是 `INDEX RANGE SCAN` 仍然慢嗎？問題可能在回表太多（見「回表與覆蓋索引」）、統計過期或查詢被高頻重複呼叫，再加一個索引通常沒用。
4. 條件欄位被函式包住嗎？見「條件欄位被函式包住」。
5. JOIN 條件的欄位被運算式包住嗎？見「JOIN 條件的運算式方向」。
6. 子查詢裡有沒有縮小範圍的條件？見「子查詢的條件推入」。
7. 確定要補時，依「複合索引的欄位順序」決定欄位順序。

### 列出現有索引

```sql
SELECT
    i.INDEX_NAME,
    i.INDEX_TYPE,        -- 函式索引顯示 FUNCTION-BASED NORMAL
    c.COLUMN_POSITION,
    c.COLUMN_NAME
FROM DBA_INDEXES i
INNER JOIN DBA_IND_COLUMNS c
    ON c.INDEX_OWNER = i.OWNER
    AND c.INDEX_NAME = i.INDEX_NAME
WHERE i.TABLE_OWNER = 'APP'
    AND i.TABLE_NAME = 'ORDERS'
ORDER BY i.INDEX_NAME, c.COLUMN_POSITION;

SELECT e.INDEX_NAME, e.COLUMN_POSITION, e.COLUMN_EXPRESSION
FROM DBA_IND_EXPRESSIONS e
WHERE e.TABLE_OWNER = 'APP'
    AND e.TABLE_NAME = 'ORDERS'
ORDER BY e.INDEX_NAME, e.COLUMN_POSITION;
```

- 沒有 DBA 權限時把 `DBA_` 換成 `ALL_`。
- 函式索引的運算式欄位在 `DBA_IND_COLUMNS` 顯示為 `SYS_NC00006$` 這類系統產生的名稱，以 `COLUMN_POSITION` 對到 `DBA_IND_EXPRESSIONS` 取得運算式。
- `COLUMN_EXPRESSION` 是 LONG 型別，部分驅動程式會取得空值，此時改用 `SELECT DBMS_METADATA.GET_DDL('INDEX', '<index_name>', '<owner>') FROM DUAL;` 取得建立語法。

### 估算選擇率

- 等值條件先以 `COUNT(col)` 除以 `COUNT(DISTINCT col)` 估每個值平均命中的筆數。`COUNT(DISTINCT)` 不把 NULL 算成一種值，分子用 `COUNT(col)`，避免高估。
- 平均值只在資料分佈平均時成立。以 `GROUP BY col` 查每個值的實際筆數，同一欄位可能只有少數值命中比例小，索引只對查詢這些值的條件有幫助。
- 範圍條件以 `COUNT(1)` 加上實際查詢範圍的條件，算出命中筆數，再除以全表筆數。
- 需要回表時，多少比例才算小沒有固定門檻。索引含查詢需要的全部欄位或能省掉排序時，命中較多也可能比全表掃描划算，以兩種計畫的實際 `Buffers` 比較。

### 回表與覆蓋索引

- 比較索引那一步與 `TABLE ACCESS BY INDEX ROWID` 那一步的 `A-Rows`，差距就是回表後被 `filter` 丟掉的筆數。例如索引取出 50,000 筆、回表後依日期條件只剩 4,242 筆時，把該條件欄位加進索引，在索引就先過濾。
- Oracle 沒有 SQL Server 的 `INCLUDE` 子句。要讓查詢不回表，把需要的欄位直接加進複合索引，排在過濾條件用的欄位之後，例如 `(CUSTOMER_ID, ORDER_DATE, AMOUNT)`。
- 每多一個欄位，索引變大、DML 維護成本變高。只對執行頻率高且需要欄位少的查詢這樣做；需要的欄位多到索引接近整張表時，接受回表。

### 條件欄位被函式包住

是否需要包住欄位先依 SKILL.md 共通規範「保守寫法的查證」判定。以實際資料確認時，計算原值與處理後的值不一致的筆數：

```sql
SELECT
    COUNT(1) AS TOTAL_ROWS,
    SUM(CASE WHEN o.STATUS <> UPPER(TRIM(o.STATUS)) THEN 1 ELSE 0 END) AS DIRTY_ROWS
FROM ORDERS o;
```

- `DIRTY_ROWS` 為 0 時，拿掉函式不改變目前的結果。這只證明現有資料乾淨，寫入端之後寫入不一致的值時結果會改變。
- 回覆中註明寫入端也須維持寫入值的一致。
- 無法拿掉函式時，處理方式見 SKILL.md Oracle 專屬節「Function-Based Index」。

### JOIN 條件的運算式方向

JOIN 條件的運算式包住哪張表的欄位，決定索引能用幾欄。哪張表先取資料、哪張表被索引查找，由 Optimizer 依成本決定，與 `ON` 或 `JOIN` 的書寫順序無關。

- 被查找那張表的欄位是原始欄位時，另一側的運算式已經算得出值，索引各欄都能用。
- 被查找那張表的欄位包在運算式裡時，Oracle 無法反推要找的值，索引只剩前面不受影響的欄位，每一筆外層資料都要掃過一大段索引。
- 改法是補一條方向相反的等價條件，讓兩個方向被查找的都是原始欄位。例如 `'D' || o.ORDER_NO = l.LOG_ORDER_NO` 再補 `o.ORDER_NO = SUBSTR(l.LOG_ORDER_NO, 2)`。兩條都保留，只留其中一條時另一個方向仍用不上索引。

補條件前確認兩條條件對現有資料等價，不等價時不補：

- NULL：Oracle 的 `||` 遇到 NULL 回傳另一邊的值，`'D' || NULL` 是 `'D'`。原條件會讓 `ORDER_NO` 為 NULL 的資料對到值為 `'D'` 的紀錄，補上等價條件後就對不到，先查 NULL 的筆數。
- 前綴：`SUBSTR(x, 2)` 只依位置去掉第一個字元，不檢查它是不是 `D`，`E123` 也會對到 `123`。兩條並存時由原條件把關。
- 型別：任一側是 `CHAR`，或兩側型別不同而有隱含轉換時，尾端空白與轉換規則可能讓兩條結果不同，依實際型別確認。

### 子查詢的條件推入

子查詢以 `ROW_NUMBER() OVER (PARTITION BY ...)` 取每組最新一筆，且子查詢內沒有縮小範圍的條件時，效能取決於 Optimizer 是否把外層 JOIN 條件推進子查詢。

- 有推入時，計畫出現 `VIEW PUSHED PREDICATE`，子查詢那幾步的 Predicate Information 有引用外層欄位的條件，例如 `access("X"."ORDER_ID"="O"."ORDER_ID")`，子查詢每次只讀一組資料。確認推入要看 Predicate，不只看計畫形狀。
- 沒推入時，計畫是 `VIEW` 底下接 `WINDOW SORT` 與整張表的 `TABLE ACCESS FULL`，先排序整張明細表再 JOIN，讀取量與排序記憶體取決於整張明細表，記憶體不夠時用到 TEMP。
- 有推入時不改寫。沒推入時，把縮小範圍的條件直接寫進子查詢，例如 `WHERE x.ORDER_ID IN (SELECT ORDER_ID FROM ORDERS WHERE CUSTOMER_ID = :customer_id)`，之後是否推入都不影響。
- 縮小範圍優先用主鍵。改用明細表自己的欄位（例如明細表也有 `CUSTOMER_ID`）時，先確認明細表與主表的該欄位沒有對不上的資料，否則改寫後會有資料從結果中消失。

### 複合索引的欄位順序

- 條件用到全部欄位或前面幾個欄位時，索引才能直接定位範圍。最常用於條件的欄位放前面。
- 等值條件的欄位放前面、範圍條件的欄位放後面。`(CUSTOMER_ID, ORDER_DATE)` 只讀一個客戶的一小段；`(ORDER_DATE, CUSTOMER_ID)` 要讀範圍內所有客戶的資料，`CUSTOMER_ID` 落在 `filter`。
- `INDEX SKIP SCAN` 只在第一個欄位的值很少、後面欄位的值很多時才划算，不以它取代正確的欄位順序。
- 資料列新增或刪除時表上所有索引都要更新。補索引前列出其他會一起受益的查詢，作為是否值得增加維護成本的依據。

## 驗證調整結果

執行時間的落差可能只來自主機當下的資源使用率，以執行計畫的變化驗證：

- 取資料方式是否從 `TABLE ACCESS FULL` 變成預期的 `INDEX RANGE SCAN`。
- 邏輯讀取（`Buffers`）是否下降。
- 結果筆數是否不變。改索引不應改變查詢結果，筆數變了代表有地方弄錯。
