window.DemoText = {
  "demoId": "＜Demo 識別碼＞",
  "screens": {
    "screen-template": {
      "views": {
        "list": {
          "summary": "＜一句話說明此畫面的主要目的＞",
          "businessQuestions": [
            {
              "text": "＜要客戶決定的業務事項與影響的畫面行為＞",
              "why": {
                "kind": "矛盾",
                "detail": "＜兩處依據不一致之處＞"
              },
              "bases": [
                {
                  "doc": "＜文件名稱 A＞",
                  "location": "＜文件內位置＞",
                  "excerpt": "＜原文逐字摘錄＞"
                },
                {
                  "doc": "＜文件名稱 B＞",
                  "location": "＜文件內位置＞",
                  "excerpt": "＜原文逐字摘錄＞"
                }
              ],
              "nature": "文件明寫"
            }
          ],
          "annotations": [
            {
              "no": 1,
              "anchor": "list-content",
              "text": "＜說明文字＞",
              "bases": [
                {
                  "doc": "＜文件名稱＞",
                  "location": "＜文件內位置＞",
                  "excerpt": "＜原文逐字摘錄＞"
                }
              ],
              "nature": "文件明寫"
            }
          ]
        },
        "detail": {
          "summary": "＜一句話說明此子頁的主要目的＞",
          "businessQuestions": [],
          "annotations": [
            {
              "no": 1,
              "anchor": "detail-content",
              "text": "＜說明文字＞"
            }
          ]
        }
      },
      "dialogs": {
        "sample-dialog": {
          "annotations": [
            {
              "no": 1,
              "anchor": "dialog-content",
              "text": "＜說明文字＞"
            }
          ]
        }
      }
    }
  }
};
