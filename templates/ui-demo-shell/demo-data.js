/*
 * Demo 資料範本。
 * 以 script 標籤載入並掛載 window.DemoData，不使用 fetch 讀取 JSON，
 * 確保 file:// 協定下雙擊 client.html 或 dev.html 即可開啟。
 * 客戶版（client.html）與開發版（dev.html）共用本檔與 screens/。
 *
 * 畫面層保留真實產品文案；設計理由、開發註記、模擬限制與待確認項只放外框或交接資料。
 *
 * 依據標註：待確認業務問題、陳述由文件推得之業務規則的註解與每列版面層級，都附 bases、nature、inferredFrom。
 * 本檔資料屬對外資料，bases 的 doc 與 location 寫「文件名稱」加「文件內位置」（頁籤與列、章節標題、頁碼、畫面名稱），
 * 不寫檔案路徑與行號。excerpt 為原文逐字摘錄，至多兩句。格式定義見 requirement-context skill「依據標註」。
 */
window.DemoData = {
  // Demo 識別碼，區分不同 Demo 保存的標註。格式 ^[a-z0-9]+(-[a-z0-9]+)*$，8 至 80 字元，
  // 產出時為 <demo-name>-<8 位隨機小寫英數>，改版時沿用原值。
  id: '＜Demo 識別碼＞',

  title: '＜Demo 名稱＞',

  // 支援的裝置寬度，依序成為寬度切換按鈕，第一項為初始寬度。
  // label 為非空字串，width 為正整數（px）。內容取自需求摘要「Demo 版本」的支援裝置。
  // 只有一項時不顯示寬度切換，空陣列時畫面寬度填滿可用空間。
  devices: [
    { label: '桌面', width: 1280 },
    { label: '手機', width: 390 }
  ],

  // 下列畫面是供直接開啟範本目錄預覽外框的示範項目，指向範本的畫面骨架。
  // 複製到 Demo 目錄時骨架不會一起複製，產出時須把此項換成實際畫面，不保留示範項目。
  screens: [
    {
      // 畫面識別字，同時作為 screens/ 下的檔名
      id: 'screen-template',

      // 顯示於左側畫面清單
      name: '＜畫面名稱＞',

      // 畫面層檔案的相對路徑
      file: 'screens/_screen-template.html',

      // 子頁（頁籤、流程步驟、明細頁）各自登記於 views，清單顯示為功能下的第二層。
      // 沒有子頁的畫面省略 views，summary、layers、businessQuestions、designPending、techChecks、substitutes、
      // annotations 直接寫在畫面上，patternSources 寫在 interaction 內。
      // 有 views 時說明面板只讀子頁的欄位，不回退到畫面層。
      // 子頁欄位：id 對應畫面檔的 data-view-id；name 為清單名稱；file 選填，子頁在另一個檔案時才寫（不得含 #）。
      views: [
        {
          id: 'list',
          name: '＜子頁名稱＞',
          // 一句話說明此畫面的主要目的。兩版外框皆顯示於「畫面用途」。
          summary: '＜一句話說明此畫面的主要目的＞',

          // 版面層級歸類。開發版外框顯示於「版面層級」，第 4 欄「依據」顯示 bases 與 nature。
          // level 取 P0 主要動作區 / P1 次要資訊區 / P2 罕用收折區
          // reason 以業務行為陳述，不使用視覺詞彙
          // bases 為非空陣列，每筆 { doc, location, excerpt }；缺少時依據欄顯示「未附依據」。
          // nature 取 文件明寫 / 推論；推論時 inferredFrom 寫推論來源（由哪筆依據或哪個相鄰規則推得）。
          layers: [
            {
              block: '＜區塊名＞',
              level: 'P0 主要動作區',
              reason: '＜以業務行為陳述的理由＞',
              bases: [{ doc: '＜文件名稱＞', location: '＜文件內位置＞', excerpt: '＜原文逐字摘錄＞' }],
              nature: '文件明寫'
            }
          ],

          // 要客戶決定的業務事項，兩版外框皆顯示於「待確認業務問題」，不封鎖已確認操作。
          // text 為一句話，寫出要客戶決定的業務事項與影響的畫面行為，不含技術或版面用語。
          // why.kind 取 矛盾（兩處依據不一致）/ 缺漏（依據沒有涵蓋某情境）/ 多種讀法（同一句有兩種以上解讀）；
          // why.detail 為一句說明，多種讀法時逐一列出讀法。
          // bases 列出提出此問題的依據，矛盾類至少兩筆。沒有文件依據時寫一筆只含 doc 的依據，doc 為「無文件依據」，nature 為推論並寫 inferredFrom。
          // 字串項目仍可渲染為一句文字，供開啟既有 Demo 使用；新產出的 Demo 一律寫物件。
          businessQuestions: [
            {
              text: '＜要客戶決定的業務事項與影響的畫面行為＞',
              why: { kind: '矛盾', detail: '＜兩處依據不一致之處＞' },
              bases: [
                { doc: '＜文件名稱 A＞', location: '＜文件內位置＞', excerpt: '＜原文逐字摘錄＞' },
                { doc: '＜文件名稱 B＞', location: '＜文件內位置＞', excerpt: '＜原文逐字摘錄＞' }
              ],
              nature: '文件明寫'
            }
          ],

          // 版面、元件或視覺的待決定事項，開發版外框顯示於「設計待決定事項」，不封鎖已確認操作。
          // 每筆包含 text 與 candidates，candidates 列未確認的候選值（字串陣列，可為空）。
          // 請求的版本含客戶版時，未確認的候選值只寫在此處，不呈現在畫面層。
          designPending: [],

          // 需技術驗證才能確認的事項，開發版外框顯示於「技術驗證待辦」。每筆一句話。
          techChecks: [],

          // 替身每筆必填非空字串：component: 被替代的真實元件名稱（基準元件名稱）、
          // samplePath: 絕對樣本位置、contractSource: 指定基準契約定位、
          // differences: 真實元件差異。
          // 開發版外框顯示 component、differences、contractSource，兩版外框皆不顯示 samplePath。
          substitutes: [],

          // 每筆包含 operation 與 source，定位基準模式或使用者確認來源。開發版外框顯示於「操作依據」。
          patternSources: [],

          // 註解編號。兩版外框皆顯示。anchor 等於畫面元素的 data-anchor
          // 註解陳述由文件推得的業務規則時，必填 bases 與 nature（推論另填 inferredFrom），註解清單行之下顯示依據；
          // 只描述畫面行為的註解可省略，省略時不顯示依據行。
          annotations: [
            {
              no: 1,
              anchor: 'list-content',
              text: '＜說明文字＞',
              bases: [{ doc: '＜文件名稱＞', location: '＜文件內位置＞', excerpt: '＜原文逐字摘錄＞' }],
              nature: '文件明寫'
            }
          ]
        },
        {
          id: 'detail',
          name: '＜子頁名稱＞',
          summary: '＜一句話說明此子頁的主要目的＞',
          layers: [],
          businessQuestions: [],
          designPending: [],
          techChecks: [],
          substitutes: [],
          patternSources: [],
          annotations: [{ no: 1, anchor: 'detail-content', text: '＜說明文字＞' }]
        }
      ],

      interaction: {
        // 切頁、頁籤、展開、彈窗、驗證回饋的子集，每項須有模式來源。兩版外框皆不呈現。
        allowedOperations: [],
        // 已確認的離線固定假資料，畫面複製後操作，重載重新初始化。兩版外框皆不呈現。
        fixedData: {}
      },

      // 彈窗不列入畫面清單，開啟時顯示自己的註解。id 對應畫面檔的 data-dialog-id。各子頁共用。
      dialogs: [
        {
          id: 'sample-dialog',
          name: '＜彈窗名稱＞',
          annotations: [{ no: 1, anchor: 'dialog-content', text: '＜說明文字＞' }]
        }
      ]
    }
  ]
};
