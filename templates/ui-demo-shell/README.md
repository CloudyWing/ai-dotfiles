# Demo 外框範本

供 `Prototyper` sub-agent 產出 Demo 畫面時複製的起點。範本本身不含任何專案專屬內容，所有視覺數值於複製後依樣式基準檔填入。

## 使用步驟

以下步驟適用外框版本（客戶版、開發版）。精簡版只執行步驟 1、3、4 並產出 `screens/` 目錄，執行步驟 3 前先把本範本的 `screens/screen.css` 複製到該目錄，其餘依下節「版本」處理。

1. 依 `skills/uiux/SKILL.md`「基準輸入與確認狀態」核對呼叫端選定的 app-name、baseline-path、sample-path、用途及 confirmed-choices，並確認呼叫端提供版本與支援裝置。錯配或缺漏時停止並指出缺件位置；缺基準交回協調者依 `uiux-baseline`「協調者基準準備」處理。
2. 將本目錄複製到 `<work-root>/.local/ai-sessions/ui-demo/<demo-name>/`，不複製 `README.md` 與 `screens/_screen-template.html`，並刪除未請求版本的入口檔（`client.html` 或 `dev.html`）。未請求開發版時一併刪除 `annotate.js`。`<demo-name>` 取自需求主題，使用 kebab-case。
3. 依指定 baseline-path 的「已統一慣例」及 confirmed-choices 填入 `screens/screen.css` 的 token 值；候選與正式採用依 `uiux` 的同一程序。
4. 以本範本目錄（`~/.ai-agents/templates/ui-demo-shell/`）的 `screens/_screen-template.html` 為起點，逐一產出畫面檔，檔名對應 `demo-data.js` 的 `id`。
5. 於 `demo-data.js` 登記支援裝置（`devices`）、畫面清單（以實際畫面取代範本的示範項目）、版面層級、註解及下方「替身與有限互動」的宣告資料；依該章初始化畫面固定資料。
6. 以瀏覽器開啟請求版本的入口檔（`client.html`、`dev.html`）確認。無須架站，雙擊即可。

## 版本

| 版本 | 讀者 | 保留的檔案 |
| --- | --- | --- |
| 客戶版 | 客戶（需求訪談時由使用者在旁操作說明） | `client.html`、`shell.css`、`shell.js`、`demo-data.js`、`screens/`，不含 `annotate.js` |
| 開發版 | 系統設計師 | `dev.html`、`shell.css`、`shell.js`、`annotate.js`、`demo-data.js`、`screens/` |
| 精簡版 | `Architect` | 僅 `screens/` 目錄 |

- 客戶版與開發版合稱外框版本。兩者同時請求時寫入同一目錄，共用同一份 `screens/` 與 `demo-data.js`，兩版共同畫面因此一致。
- 精簡版不複製外框，層級說明改寫入 `design.md` 的版面資訊層級章節。精簡版與外框版本同時請求時，精簡版另放 `ui-demo/<demo-name>-lite/`。
- 請求的版本含客戶版時，畫面層只使用已確認值；未確認的候選值只以文字列在 `designPending`，由開發版顯示。

## 產品文案與設計註記分離

畫面層保留真實產品文案，例如日期格式提示、必填錯誤、空資料引導與業務備註欄位；設計理由、開發註記、模擬限制與待確認項只放外框或交接資料。畫面層須可單獨開啟並呈現成品外觀。

外框版本將設計註記放入外框說明面板與可關閉的座標註解；精簡版放入交接資料。進入操作時關閉座標註解，關閉時移除疊層與註解清單 DOM；開啟註解時 iframe 唯讀。

### 外框說明面板內容

說明面板的區塊依版本固定如下，不自行增設區塊。客戶版入口檔不含開發版專屬區塊的 DOM。

| 區塊 | 資料來源 | 客戶版 | 開發版 |
| --- | --- | --- | --- |
| 畫面用途 | `summary` | 顯示 | 顯示 |
| 版面層級（區塊、層級、理由、依據四欄） | `layers` | 不含 | 顯示 |
| 待確認業務問題（含提問原因與依據） | `businessQuestions` | 顯示 | 顯示 |
| 設計待決定事項 | `designPending` | 不含 | 顯示 |
| 技術驗證待辦 | `techChecks` | 不含 | 顯示 |
| 替身與真實元件 | `substitutes` 的 component、differences、contractSource | 不含 | 顯示 |
| 操作依據 | `interaction.patternSources` | 不含 | 顯示 |
| 註解（陳述由文件推得的業務規則時，清單行之下附依據） | `annotations` | 顯示 | 顯示 |

開發版面板依上表由上而下排列，畫面用途之後依序為版面層級、待確認業務問題、設計待決定事項、技術驗證待辦、替身與真實元件、操作依據、註解。開發版工具列另有「標註模式」按鈕，開啟後顯示的標註浮動面板屬工具列功能，不是上表的說明面板區塊。

| 內容 | 去處 |
| --- | --- |
| 樣本路徑、固定資料、允許操作 | `demo-data.js` 與 Prototyper 回報，兩版外框皆不顯示 |
| 模擬限制（固定資料、不連線、不寫入） | 頁首固定一句，不逐條寫成註解 |
| 色彩與樣式來源 | 視覺數值對照，只放 Prototyper 回報 |
| 寬度切換按鈕 | 依 `devices` 產生；只登記一種寬度時不顯示切換 |

- `businessQuestions` 每筆為物件，`text` 以一句話寫出要客戶決定的業務事項與影響的畫面行為，不含技術或版面用語；`why`、`bases`、`nature` 的寫法見下節「依據標註欄位」。字串項目僅為讓開啟既有 Demo 時照原文顯示而保留，新產出的 Demo 不使用。
- `designPending` 寫版面、元件或視覺的待決定事項，`candidates` 列未確認的候選值。
- `techChecks` 寫需技術驗證才能確認的事項。
- 註解只寫該區塊的業務規則或使用者會看到的行為。

### 依據標註欄位

`businessQuestions`、`layers`、`annotations` 的依據欄位定義於 `requirement-context` skill「依據標註」，本範本只規定資料結構與顯示。

| 欄位 | 適用項目 | 寫法 |
| --- | --- | --- |
| `why` | `businessQuestions` | `{ kind, detail }`。`kind` 取 `矛盾`、`缺漏`、`多種讀法`；`detail` 為一句說明，`多種讀法` 逐一列出讀法 |
| `bases` | `businessQuestions`、`layers`、`annotations` | 陣列，每筆 `{ doc, location, excerpt }`，依序為文件名稱、文件內位置、原文逐字摘錄（至多兩句）。矛盾類至少兩筆。沒有文件依據時寫一筆只含 `doc` 的依據，`doc` 為「無文件依據」，外框只顯示「依據：無文件依據」 |
| `nature` | 同上 | `文件明寫` 或 `推論` |
| `inferredFrom` | `nature` 為 `推論` 時 | 推論來源，寫由哪筆依據或哪個相鄰規則推得 |

- Demo 資料屬對外資料，`doc` 與 `location` 只寫文件名稱與文件內位置（頁籤與列、章節標題、頁碼、畫面名稱），不寫檔案路徑、行號與 repo 內部代碼。
- `businessQuestions` 與 `layers` 缺少 `bases` 時，外框以「未附依據」顯示；`annotations` 缺少 `bases` 時不顯示依據行。陳述由文件推得之業務規則的註解必須附 `bases`。
- 開發版版面層級表為區塊、層級、理由、依據四欄；兩版的待確認業務問題在問題文字之下依序顯示提問原因與依據。

## 替身與有限互動

先以呼叫端的 sample-path 與 baseline-path 對照元件，替身外觀取自樣本頁，操作方式與能力依元件契約。樣本無 JS 而無法重現的外觀列入差異及待確認，正式交付前由協調者釐清，不宣稱已相符。

1. 逐畫面填 substitutes。每筆 component、samplePath、contractSource、differences 皆為非空字串，分別記錄被替代的真實元件名稱（基準元件名稱）、絕對樣本路徑、指定基準的契約定位及真實元件差異。無替身填空陣列，並在 Prototyper 回報與精簡版交接資料明記「無替身」。開發版外框顯示 component、differences、contractSource，samplePath 不顯示。
2. 填 interaction.allowedOperations，僅宣告切頁、頁籤、展開、彈窗、驗證回饋五種操作的子集。每項須有基準記錄或使用者確認來源，記於 patternSources 的 operation 與 source。未記錄的能力或流程若需使用者決定，涉及業務行為（流程是否存在、步驟順序、欄位與業務規則）者填入 businessQuestions，涉及呈現方式（版面、元件、視覺值）者填入 designPending，並交回協調者，停止該正式流程，不自行設計；兩者只顯示，不封鎖已確認操作。需技術驗證才能確認的事項填入 techChecks。
3. 填 interaction.fixedData，使用已確認的離線固定假資料物件，以本機原生 JS 模擬必要操作；範本預設為空物件，不虛構日曆、業務紀錄或能力。allowedOperations、patternSources、businessQuestions、designPending、techChecks 預設空陣列。allowedOperations 為空時畫面僅供檢視，重設仍可用。
4. 外框版本依「外框說明面板內容」呈現各版區塊，固定資料與允許操作留在 `demo-data.js` 與回報。精簡版僅產 screens，將同一份宣告與限制放入協調者交接資料；版面層級另交 Architect，維持產品畫面與設計註記分離。

### 固定資料初始化與重設

外框版本每個畫面以本機 script 載入同一份 ../demo-data.js，在 body 的 data-screen-id 填自身 screen.id，取得 interaction.fixedData 後複製為可變操作狀態，保留固定物件原值。以下腳本內嵌在畫面底部；畫面的呈現及已確認事件處理使用 demoState，不新增獨立腳本檔。

~~~html
<script src="../demo-data.js"></script>
<script>
  var screenId = document.body.getAttribute('data-screen-id');
  var screenData = window.DemoData.screens.find(function (screen) {
    return screen.id === screenId;
  });
  var fixedData = screenData && screenData.interaction
    ? screenData.interaction.fixedData || {}
    : {};
  var demoState = JSON.parse(JSON.stringify(fixedData));
  document.addEventListener('submit', function (event) {
    event.preventDefault();
  });
</script>
~~~

精簡版把同一份已確認固定資料內嵌於畫面腳本，複製為操作狀態；提交同樣以 type=button 或 preventDefault 阻擋原生表單網路送出。兩種形式均不使用 fetch、XHR、WebSocket、外部導航、真實寫入或 localStorage。

外框版本使用外框 resetDemo 重設入口，先關閉座標註解，再重載目前本機畫面，保留選取索引；畫面重新複製固定資料並還原初始狀態。精簡版以重載本機頁面為重設入口，交接資料記錄開啟方式。外框只呈現宣告，不讀取 iframe DOM 或內頁狀態。畫面底部保留範本 `screens/_screen-template.html` 內建的標註接收端腳本，與上列固定資料腳本並存，不刪除。

## 開發版點選標註

開發版工具列的「標註模式」讓系統設計師直接點選畫面中的元素，輸入修改意見並加入清單，再複製成 prompt 交給 Agent 修改畫面。客戶版入口不載入 `annotate.js`，也沒有此按鈕。

- 開啟標註模式時，註解模式自動關閉；開啟註解模式時，標註模式自動關閉。
- 切換畫面時標註模式維持開啟，未加入清單的點選結果捨棄；清單跨畫面保留，每筆記錄畫面 id。
- 外框在 1 秒內沒有收到畫面回覆 `annotate:ready` 時，面板提示該畫面缺少標註接收端，常見原因是畫面以舊版範本產生。
- 複製 prompt 時先用瀏覽器剪貼簿 API，不可用時改用隱藏文字框，仍失敗時顯示已選取全文的文字框，請使用者按 Ctrl+C。

外框與畫面以 `window.postMessage` 溝通。`file://` 下來源為 `null`，訊息的 targetOrigin 使用 `'*'`，接收端以 `event.source` 比對來源。

| 方向 | 訊息 `source` 與 `type` | 內容 |
| --- | --- | --- |
| 外框到畫面 | `demo-shell`、`annotate:start` | 開始點選 |
| 外框到畫面 | `demo-shell`、`annotate:stop` | 停止點選 |
| 畫面到外框 | `demo-annotate-agent`、`annotate:ready` | 收到 start 後回覆 |
| 畫面到外框 | `demo-annotate-agent`、`annotate:pick` | `payload` 為 `{ selector, testId, rect, styles, tagName, text }` |
| 畫面到外框 | `demo-annotate-agent`、`annotate:cancel` | 在畫面按 Esc |

## 技術限制

範本刻意維持零建置與零相依，需遵守下列限制：

- 不使用任何前端框架、CDN 資源、建置工具或套件安裝。
- 不使用 `fetch` 或 XHR。資料以 `demo-data.js` 掛載 `window.DemoData` 提供，因為 `file://` 協定下讀取本機 JSON 會被瀏覽器阻擋。
- `shell.js` 不存取 `iframe` 內部的 DOM，僅設定 `src`、尺寸及註解互斥的操作狀態，避開 `file://` 下的跨文件存取限制。開發版的標註模式以 `window.postMessage` 與畫面溝通，擷取元素資訊的程式放在畫面端載入的 `annotate.js`，訊息見「開發版點選標註」。
- 註解氣泡以百分比座標定位於 `iframe` 上方的疊層，座標範圍 0 至 100。

## 檔案結構

```plaintext
ui-demo-shell/
├── client.html         # 客戶版外框入口：畫面清單、畫面容器、說明面板、工具列
├── dev.html            # 開發版外框入口：依系統設計師關注點列出的說明面板區塊
├── shell.css           # 外框樣式，選擇器一律 .shell- 前綴
├── shell.js            # 依入口檔版本渲染面板、畫面切換、註解疊層、寬度切換、面板收合
├── annotate.js         # 開發版點選標註：外框端工具列與浮動面板、畫面端元素擷取；客戶版不帶
├── demo-data.js        # 支援裝置、畫面清單、層級說明、待確認項與註解資料
├── README.md           # 本文件，複製時不帶
└── screens/
    ├── _screen-template.html   # 純畫面層骨架，複製時不帶
    └── screen.css              # 畫面層共用樣式與 token
```
