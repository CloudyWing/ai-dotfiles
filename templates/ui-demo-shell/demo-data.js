/*
 * Demo 資料範本。
 * 以 script 標籤載入並掛載 window.DemoData，不使用 fetch 讀取 JSON，
 * 確保 file:// 協定下雙擊 client.html 或 dev.html 即可開啟。
 * 客戶版（client.html）與開發版（dev.html）共用本檔與 screens/。
 *
 * 畫面層保留真實產品文案；設計理由、開發註記、模擬限制與待確認項只放外框或交接資料。
 */
window.DemoData = {
  title: '＜Demo 名稱＞',

  // 支援的裝置寬度，依序成為寬度切換按鈕，第一項為初始寬度。
  // label 為非空字串，width 為正整數（px）。內容取自需求摘要「Demo 版本」的支援裝置。
  // 只有一項時不顯示寬度切換，空陣列時畫面容器不設固定寬度。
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

      // 一句話說明此畫面的主要目的。兩版外框皆顯示於「畫面用途」。
      summary: '＜一句話說明此畫面的主要目的＞',

      // 版面層級歸類。開發版外框顯示於「版面層級」。
      // level 取 P0 主要動作區 / P1 次要資訊區 / P2 罕用收折區
      // reason 以業務行為陳述，不使用視覺詞彙
      layers: [
        { block: '＜區塊名＞', level: 'P0 主要動作區', reason: '＜以業務行為陳述的理由＞' }
      ],

      // 要客戶決定的業務事項，兩版外框皆顯示於「待確認業務問題」，不封鎖已確認操作。
      // 每筆一句話，寫出要客戶決定的業務事項與影響的畫面行為，不含技術或版面用語。
      businessQuestions: [],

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

      interaction: {
        // 切頁、頁籤、展開、彈窗、驗證回饋的子集，每項須有模式來源。兩版外框皆不呈現。
        allowedOperations: [],
        // 已確認的離線固定假資料，畫面複製後操作，重載重新初始化。兩版外框皆不呈現。
        fixedData: {},
        // 每筆包含 operation 與 source，定位基準模式或使用者確認來源。
        // 開發版外框顯示於「操作依據」。
        patternSources: []
      },

      // 註解氣泡。兩版外框皆顯示。x 與 y 為相對於畫面容器可視區左上角的百分比，範圍 0 至 100
      annotations: [
        { no: 1, x: 12, y: 8, text: '＜說明文字＞' }
      ]
    }
  ]
};
