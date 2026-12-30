# Demo 外框範本

供 `Prototyper` sub-agent 產出 Demo 畫面時複製的起點。範本本身不含任何專案專屬內容，所有視覺數值於複製後依樣式基準檔填入。

## 使用步驟

以下步驟適用外框版本（客戶版、開發版）。精簡版只執行步驟 1、3、4 並產出 `screens/` 目錄，執行步驟 3 前先把本範本的 `screens/screen.css` 複製到該目錄，其餘依下節「版本」處理。

1. 依 `skills/uiux/SKILL.md`「基準輸入與確認狀態」核對呼叫端選定的 app-name、baseline-path、sample-path、用途及 confirmed-choices，並確認呼叫端提供版本與支援裝置。錯配或缺漏時停止並指出缺件位置；缺基準交回協調者依 `uiux-baseline`「協調者基準準備」處理。
2. 將本目錄複製到 `<work-root>/.local/ai-sessions/ui-demo/<demo-name>/`，不複製 `README.md` 與 `screens/_screen-template.html`，並刪除未請求版本的入口檔（`client.html` 或 `dev.html`）。`<demo-name>` 取自需求主題，使用 kebab-case。
3. 依指定 baseline-path 的「已統一慣例」及 confirmed-choices 填入 `screens/screen.css` 的 token 值；候選與正式採用依 `uiux` 的同一程序。
4. 以本範本目錄（`~/.ai-agents/templates/ui-demo-shell/`）的 `screens/_screen-template.html` 為起點，逐一產出畫面檔，並依「畫面檔契約」標記子頁、彈窗與註解對應的元素。
5. 於 `demo-data.js` 登記下列內容，以實際畫面取代範本的示範項目。
   - Demo 名稱 `title`，顯示於頁首。
   - Demo 識別碼 `id`，格式為 `<demo-name>-<8 位隨機小寫英數>`。瀏覽器依此區分各 Demo 的標註；同一個 Demo 改版時沿用原值，既有標註會帶到新版。
   - 支援裝置 `devices`。
   - 畫面清單 `screens`，每個功能一筆。功能內的頁籤、流程步驟與明細頁各自登記在 `views`，各有自己的說明與註解；沒有子頁時省略 `views`。有 `views` 時，外框只讀子頁的說明欄位，寫在功能層的不顯示。
   - 彈窗 `dialogs`，登記在所屬功能，不出現在畫面清單，開啟時顯示自己的註解。
   - 版面層級、註解及下方「替身與有限互動」的宣告資料；依該節初始化畫面固定資料。
6. 以瀏覽器開啟請求版本的入口檔（`client.html`、`dev.html`）確認。無須架站，雙擊即可。

## 版本

| 版本 | 讀者 | 保留的檔案 |
| --- | --- | --- |
| 客戶版 | 客戶（需求訪談時由使用者在旁操作說明） | `client.html`、`shell.css`、`shell.js`、`annotate.js`、`demo-data.js`、`screens/` |
| 開發版 | 系統設計師 | `dev.html`、`shell.css`、`shell.js`、`annotate.js`、`demo-data.js`、`screens/` |
| 精簡版 | `Architect` | 僅 `screens/` 目錄 |

- 客戶版與開發版合稱外框版本。兩者同時請求時寫入同一目錄，共用同一份 `screens/` 與 `demo-data.js`，兩版共同畫面因此一致。
- 精簡版不複製外框，層級說明改寫入 `design.md` 的版面資訊層級章節。精簡版與外框版本同時請求時，精簡版另放 `ui-demo/<demo-name>-lite/`。
- 請求的版本含客戶版時，畫面層只使用已確認值；未確認的候選值只以文字列在 `designPending`，由開發版顯示。

## 產品文案與設計註記分離

畫面層保留真實產品文案，例如日期格式提示、必填錯誤、空資料引導與業務備註欄位；設計理由、開發註記、模擬限制與待確認項只放外框或交接資料。畫面層須可單獨開啟並呈現成品外觀。

外框版本將設計註記放入外框說明面板與可關閉的註解；精簡版放入交接資料。註解開啟時畫面仍可操作，編號不擋住點擊；關閉時移除編號與註解清單。

### 外框說明面板內容

說明面板顯示目前子頁的內容，彈窗開啟時註解區改為該彈窗的註解。區塊依版本固定如下，不自行增設區塊。客戶版入口檔不含開發版專屬區塊的 DOM。

| 區塊 | 資料來源 | 客戶版 | 開發版 |
| --- | --- | --- | --- |
| 畫面用途 | `summary` | 顯示 | 顯示 |
| 版面層級（區塊、層級、理由、依據四欄） | `layers` | 不含 | 顯示 |
| 待確認業務問題（含提問原因與依據） | `businessQuestions` | 顯示 | 顯示 |
| 設計待決定事項 | `designPending` | 不含 | 顯示 |
| 技術驗證待辦 | `techChecks` | 不含 | 顯示 |
| 替身與真實元件 | `substitutes` 的 component、differences、contractSource | 不含 | 顯示 |
| 操作依據 | `patternSources`，有 `views` 時寫在子頁，沒有時寫在 `interaction` 內 | 不含 | 顯示 |
| 註解（陳述由文件推得的業務規則時，清單行之下附依據） | `annotations` | 顯示 | 顯示 |

開發版面板依上表由上而下排列，畫面用途之後依序為版面層級、待確認業務問題、設計待決定事項、技術驗證待辦、替身與真實元件、操作依據、註解。兩版工具列都有「標註」的「關閉」「檢視」「編輯」按鈕與「標註清單」按鈕，開啟後顯示的標註浮動面板屬工具列功能，不是上表的說明面板區塊。

| 內容 | 去處 |
| --- | --- |
| 樣本路徑、固定資料、允許操作 | `demo-data.js` 與 Prototyper 回報，兩版外框皆不顯示 |
| 模擬限制（固定資料、不連線、不寫入） | 頁首固定一句，不逐條寫成註解 |
| 色彩與樣式來源 | 視覺數值對照，只放 Prototyper 回報 |
| 寬度切換按鈕 | 依 `devices` 產生；只登記一種寬度時不顯示切換 |

- `businessQuestions` 每筆為物件，`text` 以一句話寫出要客戶決定的業務事項與影響的畫面行為，不含技術或版面用語；`why`、`bases`、`nature` 的寫法見下節「依據標註欄位」。字串項目僅為讓開啟既有 Demo 時照原文顯示而保留，新產出的 Demo 不使用。
- `designPending` 寫版面、元件或視覺的待決定事項，`candidates` 列未確認的候選值。
- `techChecks` 寫需技術驗證才能確認的事項。
- 註解只寫該區塊的業務規則或使用者會看到的行為。每筆以 `anchor` 指定對應元素的 `data-anchor`；對不到元素時只列在清單並加註，不顯示編號。

### 依據標註欄位

`businessQuestions`、`layers`、`annotations` 的依據欄位定義於 `requirement-context` skill「依據標註」，本範本只規定資料結構與顯示。

| 欄位 | 適用項目 | 寫法 |
| --- | --- | --- |
| `why` | `businessQuestions` | `{ kind, detail }`。`kind` 取 `矛盾`、`缺漏`、`多種讀法`；`detail` 為一句說明，`多種讀法` 逐一列出讀法 |
| `bases` | `businessQuestions`、`layers`、`annotations` | 陣列，每筆 `{ doc, location, excerpt }`，依序為文件名稱、文件內位置、原文逐字摘錄（至多兩句）。矛盾類至少兩筆。沒有文件依據時寫一筆只含 `doc` 的依據，`doc` 為「無文件依據」，外框顯示「依據：無文件依據」，並照常顯示性質與推論來源 |
| `nature` | 同上 | `文件明寫` 或 `推論` |
| `inferredFrom` | `nature` 為 `推論` 時 | 推論來源，寫由哪筆依據或哪個相鄰規則推得 |

- Demo 資料屬對外資料，`doc` 與 `location` 只寫文件名稱與文件內位置（頁籤與列、章節標題、頁碼、畫面名稱），不寫檔案路徑、行號與 repo 內部代碼。
- `businessQuestions` 與 `layers` 缺少 `bases` 時，外框以「未附依據」顯示；`annotations` 缺少 `bases` 時不顯示依據行。陳述由文件推得之業務規則的註解必須附 `bases`。
- 開發版版面層級表為區塊、層級、理由、依據四欄；兩版的待確認業務問題在問題文字之下依序顯示提問原因與依據。

## 替身與有限互動

先以呼叫端的 sample-path 與 baseline-path 對照元件，替身外觀取自樣本頁，操作方式與能力依元件契約。樣本無 JS 而無法重現的外觀列入差異及待確認，正式交付前由協調者釐清，不宣稱已相符。

1. 逐畫面填 substitutes，有 `views` 時逐子頁填。每筆 component、samplePath、contractSource、differences 皆為非空字串，分別記錄被替代的真實元件名稱（基準元件名稱）、絕對樣本路徑、指定基準的契約定位及真實元件差異。無替身填空陣列，並在 Prototyper 回報與精簡版交接資料明記「無替身」。開發版外框顯示 component、differences、contractSource，samplePath 不顯示。
2. 填 interaction.allowedOperations，僅宣告切頁、頁籤、展開、彈窗、驗證回饋五種操作的子集。每項須有基準記錄或使用者確認來源，記於 patternSources 的 operation 與 source。未記錄的能力或流程若需使用者決定，涉及業務行為（流程是否存在、步驟順序、欄位與業務規則）者填入 businessQuestions，涉及呈現方式（版面、元件、視覺值）者填入 designPending，並交回協調者，停止該正式流程，不自行設計；兩者只顯示，不封鎖已確認操作。需技術驗證才能確認的事項填入 techChecks。
3. 填 interaction.fixedData，使用已確認的離線固定假資料物件，以本機原生 JS 模擬必要操作；範本預設為空物件，不虛構日曆、業務紀錄或能力。allowedOperations、patternSources、designPending、techChecks 預設空陣列；businessQuestions 附一筆示範項目，沒有待確認問題時改為空陣列。allowedOperations 為空時畫面僅供檢視，還原仍可用。
4. 外框版本依「外框說明面板內容」呈現各版區塊，固定資料與允許操作留在 `demo-data.js` 與回報。精簡版僅產 screens，將同一份宣告與限制放入協調者交接資料；版面層級另交 Architect，維持產品畫面與設計註記分離。

### 固定資料初始化與還原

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
    // method="dialog" 的表單只關閉彈窗，不送出資料
    if (event.target.getAttribute('method') !== 'dialog') {
      event.preventDefault();
    }
  });
</script>
~~~

精簡版把同一份已確認固定資料內嵌於畫面腳本，複製為操作狀態；提交同樣以 type=button 或 preventDefault 阻擋原生表單網路送出。兩種形式均不使用 fetch、XHR、WebSocket、外部導航、真實寫入或 localStorage。這項限制適用於畫面層，外框以 localStorage 保存標註。

外框版本以「還原畫面資料」重新載入目前子頁的畫面檔，畫面重新複製固定資料並回到初始狀態，頁首短暫顯示提示。目前子頁、註解開關、標註與預覽大小維持不變。精簡版以重新載入頁面還原，交接資料記錄開啟方式。

## 畫面檔契約

外框讀不到 `iframe` 內的 DOM，畫面以下列屬性與函式說明目前位置及註解對應的元素。

| 屬性或函式 | 規定 |
| --- | --- |
| `data-screen-id` | 寫在 `body`，等於 `screens[].id`。同一功能的子頁分成多個檔案時，各檔填同一個值 |
| `data-view-id` | 寫在子頁容器，等於 `views[].id`，同一時間只有一個可見。沒有 `views` 的畫面不寫 |
| `data-dialog-id` | 寫在彈窗，等於 `dialogs[].id`。關閉時從 DOM 移除或為 `display: none` |
| `data-anchor` | 註解對應的元素，值在該檔內唯一，使用 kebab-case。以程式重繪的元素每次都帶同一個值 |
| `window.showDemoView(viewId)` | 關閉所有彈窗並顯示指定子頁。畫面內的頁籤與步驟按鈕也呼叫這個函式。流程步驟須能以固定資料直接顯示，不要求先完成前一步 |

- 明細頁為獨立檔案時，在該筆 `views` 填 `file`，該檔同樣須有帶 `data-view-id` 的子頁容器。`file` 不得含 `#`。
- 畫面底部保留 `screens/_screen-template.html` 的啟動腳本，與固定資料腳本並存。腳本只在外框內載入 `annotate.js`，直接開啟畫面檔時不作用。

## 點選標註

客戶版與開發版的標註功能相同。工具列的「標註」分三種狀態，預設為「關閉」；「標註清單」開關標註面板。清單標題旁的「複製給 AI 修改」可把標註內容複製到剪貼簿，貼到 AI 對話中請它修改畫面。

| 狀態 | 畫面 | 編號 | 面板 |
| --- | --- | --- | --- |
| 關閉 | 可操作 | 不顯示 | 收起 |
| 檢視 | 可操作 | 顯示 | 可開可關，只能查看 |
| 編輯 | 點擊用於選取元素 | 顯示 | 可新增、修改與刪除 |

- 按「檢視」或「編輯」會開啟面板，列出每筆標註的內容。在「關閉」下按「標註清單」，或面板因詢問、通知自動開啟時，會切到「檢視」。在「編輯」下按 Esc 或關閉標註面板，切到「檢視」。畫面資訊尚未取得時「編輯」停用。
- 檢視狀態的面板仍可勾選要顯示的清單、只看其中一份、複製、匯出與匯入。修改中的標註可照常儲存，尚未加入清單的文字可照常加入。
- 註解與標註各自獨立，切換畫面、子頁與還原後都維持原狀。「編輯」下點擊只用於選取元素，由左側畫面清單換頁；要標註彈窗內的元素時，先開啟彈窗再切到「編輯」。彈窗開啟時點彈窗外框以外的位置，選到的是後方看得到的元素。
- 切到「檢視」或「關閉」、關閉面板、換頁或換子頁後，尚未加入清單的文字與點選的元素仍保留，重新開啟面板即可照常加入，記錄的是原本點選的位置；改點另一個元素時保留文字並改用新的元素。沒有輸入文字的點選則捨棄。「新增清單」與「改名」輸入中的名稱同樣保留；切出「編輯」時，空白或未改動的輸入欄會收起。
- 輸入區顯示所在畫面與選取元素的文字。選取器、位置與樣式收在「技術細節」，預設收合，不影響複製給 AI 的內容。
- 按下「加入清單」後立即存到瀏覽器，重新整理或重開瀏覽器後仍在。尚未加入清單的文字不儲存，重新整理頁面後不保留。
- 標註以 Demo 識別碼區分。客戶版與開發版看到相同的標註，識別碼不同的 Demo 不混用。識別碼未填或格式不符時改以資料夾位置區分，移動資料夾後會看不到原本的標註。
- 以本機檔案開啟的網頁可能共用瀏覽器儲存空間，其他本機 HTML 檔因此可能讀到標註，標註內不寫密碼等機密資料。
- 「複製給 AI 修改」的內容包含勾選顯示的全部清單，每筆寫明清單名稱與子頁。無法使用剪貼簿時，面板顯示已選取全文的文字框，請使用者按 Ctrl+C。

### 清單

一份清單裝多筆標註，代表某人某次的意見，涵蓋整個 Demo，匯出後為一個 JSON 標註檔。面板的清單選擇區列出全部清單，只有一份時也列出。

- 勾選清單即顯示它的標註，可同時勾選多份，以顏色與名稱區分。「只看這份」只勾選那一份，「全部顯示」勾選全部。勾選兩份以上時，標註列表在各清單的標註前顯示清單名稱。
- 畫面上只顯示目前子頁與開啟中彈窗的標記，子頁元素被彈窗蓋住時暫不顯示。
- 只能修改與刪除目前清單（新標註加入的那一份）的標註。在「編輯」下，有兩份以上或沒有目前清單時，以「目前編輯」選單切換；切換後該清單一併勾選顯示。取消勾選目前清單後再加入標註，該清單會重新勾選。
- 「新增清單」建立的清單成為目前清單。尚無清單就加入標註時，自動建立「清單 1」，名稱已使用時遞增。
- 「改名」可用於任何一份清單，只在「編輯」顯示；Enter 確認，Esc 只取消輸入。匯入不會切換目前清單。
- 每份清單的「更多」有「匯出」「清除標註」「移除清單」，後兩項只在「編輯」顯示。「清除標註」只能用於目前清單。
- 清除標註與移除清單前會先確認。清除保留清單名稱；移除會連同整份刪掉，這個瀏覽器不再保留。
- Demo 改版後對不到元素的標註仍列在清單，標示「找不到元素」。子頁或彈窗已移除時直接標示；只有元素消失時，開啟該子頁或彈窗後才標示。

### 匯出與匯入

- 每份清單都可以匯出，一次匯出一份；沒有標註的清單無法匯出。匯出的標註檔可在另一台電腦匯入，內容相同。
- 匯入同一份清單但內容不同的標註檔時，由使用者選擇取代或另存為新的清單，不自動合併。檔案的 Demo 識別碼與目前不同時，須確認後才載入；任一方沒有有效識別碼時無法比對，會直接載入。
- 檔案格式不符時整份不載入，並說明原因。
- 瀏覽器空間已滿或不允許儲存時，面板會提示先匯出，避免關閉頁面後遺失標註。
- 寄出 Demo 前，檢查 Demo 資料夾內有無匯出的標註檔，並確認其中的意見適合對方閱讀。

### 訊息協定

外框與畫面以 `window.postMessage` 溝通。`file://` 下來源為 `null`，訊息的 targetOrigin 使用 `'*'`，接收端以 `event.source` 比對來源。外框端由 `shell.js` 統一收發。畫面送出的訊息都帶 `docId`，外框依此忽略換頁前的舊畫面所送的訊息。

| 方向 | 訊息 `source` 與 `type` | 內容 |
| --- | --- | --- |
| 外框到畫面 | `demo-shell`、`shell:state` | 畫面點擊是否用於選取元素，以及需要回報位置的元素清單，每次都送完整狀態 |
| 外框到畫面 | `demo-shell`、`view:show` | 要顯示的子頁 |
| 畫面到外框 | `demo-annotate-agent`、`screen:ready` | 畫面載入完成，附目前子頁與開啟中的彈窗 |
| 畫面到外框 | `demo-annotate-agent`、`screen:state` | 子頁或彈窗改變，或處理完 `view:show`，附子頁是否開啟失敗 |
| 畫面到外框 | `demo-annotate-agent`、`marks:rects` | 各元素的位置，以及是否看得到、找不到 |
| 畫面到外框 | `demo-annotate-agent`、`annotate:pick` | 編輯狀態下選取的元素 |
| 畫面到外框 | `demo-annotate-agent`、`annotate:cancel` | 編輯狀態下在畫面按 Esc |

畫面載入後 1 秒內沒有送出 `screen:ready` 時，外框提示該畫面以舊版範本產生，無法同步子頁、編號與標註。

## 技術限制

範本刻意維持零建置與零相依，需遵守下列限制：

- 不使用任何前端框架、CDN 資源、建置工具或套件安裝。
- 不使用 `fetch` 或 XHR。資料以 `demo-data.js` 掛載 `window.DemoData` 提供，因為 `file://` 協定下讀取本機 JSON 會被瀏覽器阻擋。
- `shell.js` 不存取 `iframe` 內部的 DOM，僅設定 `src`（網址附上 `shell-load` 載入編號）與尺寸，並以 `window.postMessage` 與畫面溝通，避開 `file://` 下的跨文件存取限制。偵測子頁與擷取元素資訊的程式放在畫面端載入的 `annotate.js`，訊息見「訊息協定」。
- 註解編號與標註標記畫在 `iframe` 上方的疊層，位置由畫面端回報，捲動、重繪與改變預覽大小後仍在對應元素上。
- 預覽區可拖拉寬度與高度，放不下時等比縮小，工具列顯示目前尺寸與縮放比例。寬度限制在 `devices` 的最小與最大寬度之間，按裝置按鈕回到該裝置的預設大小。預覽大小不儲存。

## 檔案結構

```plaintext
ui-demo-shell/
├── client.html         # 客戶版外框入口：畫面清單、畫面容器、說明面板、工具列
├── dev.html            # 開發版外框入口：依系統設計師關注點列出的說明面板區塊
├── shell.css           # 外框樣式，除 body 外的選擇器一律 .shell- 前綴
├── shell.js            # 依入口檔版本渲染面板、兩層畫面清單、註解與標記疊層、預覽大小、還原與訊息收發
├── annotate.js         # 標註清單與浮動面板，以及畫面端的子頁偵測、位置回報與元素擷取；客戶版與開發版皆帶
├── demo-data.js        # Demo 識別碼、支援裝置、畫面與子頁清單、彈窗、層級說明、待確認項與註解資料
├── README.md           # 本文件，複製時不帶
└── screens/
    ├── _screen-template.html   # 純畫面層骨架，複製時不帶
    └── screen.css              # 畫面層共用樣式與 token
```
