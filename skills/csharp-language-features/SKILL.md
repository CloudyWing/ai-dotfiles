---
name: csharp-language-features
description: 'Use when 讀取或修改 C# 專案設定、TargetFramework 或 C# 程式碼，需判斷語言特性、非同步、型別選用，或依 project-kind 判斷 ConfigureAwait 與公開 API 相容性時。'
audience: agent
dispatch: either
policy.allow_implicit_invocation: true
---

# C# Framework Context 與語言特性

## Framework Awareness

修改 C# 程式碼前先判斷目標框架與語言版本：

- **Legacy .NET Framework**：若為 .NET Framework，例如 v4.7.2，語法上限為 C# 7.3，不使用 C# 8.0 以上特性，例如 `using var`、`switch` 運算式、Records 與 Nullable Reference Types。
- **Modern .NET**：Core、5+ 或更新版本可使用相容的現代 C# 特性。依賴注入使用傳統建構函式，不使用 Primary Constructors；Primary Constructors 容易省略參數驗證，並混淆參數、欄位與屬性的界線，只用於 record。
- **明示 LangVersion**：`.csproj` 或 `Directory.Build.props` 明示 `<LangVersion>` 時，語言版本以其為準，優先於由 `<TargetFramework>` 推論的預設版本；兩者不一致時依 `<LangVersion>` 判斷可用特性。

## Async / Await

- 依 `ai-profile` skill 的 `project-kind` 與「專案層解析」決定是否加上 `.ConfigureAwait(false)`。`library` 的非同步呼叫加上；`application` 與 `sample` 不加；未設定時不強制，沿用同專案既有寫法。
- 依本節第 1 條不加 `ConfigureAwait(false)` 的專案中（未設定時，同專案未一律加上即屬之），下列三項同時成立時，讓持有共用資源的整段不在 UI 執行緒執行，並在切換處以註解說明原因。
  1. 程式碼持有跨呼叫端共用的同步資源且持有期間包含 await，例如 `SemaphoreSlim`、自訂鎖或單一進行中工作的旗標，釋放寫在 await 之後。
  2. 呼叫端可能在 UI 執行緒啟動這段程式碼，例如 WPF、WinForms 或 Blazor Hybrid 的 renderer。
  3. 另有流程會等待該資源釋放，且可能在 UI 執行緒停止後才執行，例如 `DisposeAsync`、`IHostedService.StopAsync`，或由 `Host.Dispose()` 同步等待的釋放流程。

  切換方式依取得資源的寫法選擇。

  - 以 await 回傳 `Task` 或 `Task<TResult>` 的方法取得資源（例如 `SemaphoreSlim.WaitAsync`），且目標框架為 net8.0 以上時（多目標專案依各目標框架分別判定），在這個 await 使用 `.ConfigureAwait(ConfigureAwaitOptions.ForceYielding)`。持有期間的其他 await 維持該專案的寫法。
  - 其餘取得方式（同步取得資源，例如設定旗標；取得方法回傳 `ValueTask`、`ValueTask<TResult>` 或自訂 awaitable），或目標框架早於 net8.0 時，以 `Task.Run` 包住從取得到釋放資源的整段。`await Task.Yield()` 在 UI 執行緒會把續行排回 UI，不能代替。

  取得資源的 await 在資源空閒時同步完成，`ConfigureAwait(false)` 只對尚未完成的 await 生效，資源空閒時後續程式碼仍在 UI 執行緒執行；UI 執行緒停止後，排回 UI 的續行不再執行，資源不會釋放。`ForceYielding` 讓已完成的 await 也交出執行權，不併用 `ContinueOnCapturedContext` 時續行不排回 UI 執行緒，持有期間呼叫的元件不需要配合修改。採 `ForceYielding` 時，同一方法在釋放資源之後仍在 UI 以外的執行緒執行，因此這個方法從取得資源起不存取 UI 物件，需要更新 UI 時由呼叫端在 await 這個方法之後處理。採 `Task.Run` 時，包住的整段不存取 UI 物件，UI 更新放在 await `Task.Run` 之後。

- 依本節第 1 條不加 `ConfigureAwait(false)` 的專案中（未設定時，同專案未一律加上即屬之），長時間背景迴圈的啟動點可能在 UI 執行緒執行時，讓迴圈在執行緒集區執行；否則每次續行都排回 UI 執行緒，UI 執行緒停止後迴圈不再前進。依迴圈的承載方式處理。

  - 由 `BackgroundService` 承載的迴圈（例如輪詢排程、佇列消費）依 `csharp-background-service`。引用的 `Microsoft.Extensions.Hosting.Abstractions`（含經 `Microsoft.Extensions.Hosting` 間接引用）為 10.0 以上時，`ExecuteAsync` 已整段在背景執行緒執行，不需另外處理。早於 10.0 時，`ExecuteAsync` 以 `Task.Run` 執行迴圈並回傳該 Task，由 `BackgroundService` 保存並在停止時等待。
  - 跟隨某個物件生命週期的讀取迴圈（例如子行程輸出的讀取），由該物件在建構式或開啟方法以 `Task.Run` 啟動並保存回傳的 Task，在釋放時取消並等待它結束。
  - 迴圈內不直接存取 UI 物件。需要更新 UI 時以非同步排程方法（例如 `Dispatcher.InvokeAsync`、`Control.BeginInvoke`、元件的 `InvokeAsync`）交給 UI 執行緒，不使用會同步等待 UI 的方法（例如 `Dispatcher.Invoke`、`Control.Invoke`），避免 UI 執行緒同步等待迴圈結束時互相等待。

  上述兩種保存並在停止時等待的 Task，不屬 `csharp-background-service` 禁止的 fire-and-forget。

- 移除既有的 `ConfigureAwait(false)` 後，桌面應用程式除單元測試外，另驗證在背景工作已開始、尚未完成時（例如啟動後首次資料載入期間）關閉主視窗，行程在時間上限內結束。時間上限沿用專案 UI 測試既有的關閉逾時，沒有時由驗證者訂定，並在驗證報告寫明所用的上限與量測方式。實際視窗與 Dispatcher 的關閉時序不在一般單元測試的範圍內，`Host.Dispose()` 內部對釋放流程的同步等待也無法從專案原始碼看出。
- 移除既有的 `ConfigureAwait(false)` 後出現測試失敗時，先判斷是產品行為改變，還是測試或測試替身依賴續行的執行時機，例如以取消回呼觸發作為觀察點，或假設續行在特定執行緒執行。測試框架可能在測試執行緒安裝同步內容，移除後續行可能改在完成端的執行緒上直接執行，或延後執行。屬時序依賴時修正測試或替身，不以加回 `ConfigureAwait(false)` 讓測試通過。
- 避免 Sync-over-Async。同步介面必須呼叫非同步邏輯時，視情況使用 `.GetAwaiter().GetResult()`，不使用 `.Result` 或 `.Wait()`。
- 方法只轉發另一個 Task 結果時，直接回傳該 Task，例如 `return DoSomethingAsync();`，不增加多餘的 `async` / `await` 狀態機。該呼叫位於 `using` 範圍內時保留 `async` / `await`，否則資源會在 Task 完成前釋放（分析器 CA2025）。
- 回傳 Task 且未宣告 `async` 的方法，以 `Task.FromException()` 傳遞例外，不使用 `throw`。

## 公開 API 相容性

- **範圍**：`ai-profile` skill「專案層解析」為 `library` 的專案，且本次修改新增、移除或改變 `public` 或 `protected` 成員的簽章或可見性時適用。`application`、`sample` 與 `project-kind` 未設定時不檢查。
- **啟用判定**：專案檔或 `Directory.Build.props` 設定 `EnablePackageValidation` 為 `true`，或有 `Microsoft.CodeAnalysis.PublicApiAnalyzers` 的 `PackageReference` 且存在 `PublicAPI.Shipped.txt` 與 `PublicAPI.Unshipped.txt`，即視為已啟用。
- **已啟用**：修改後必須通過檢查。PackageValidation 在 `dotnet pack` 的 Pack 之後執行驗證（診斷如 `CP0002`）；PublicApiAnalyzers 在 `dotnet build` 產生 RS 系列診斷。失敗時修正或回報，不以抑制診斷或更新 `PublicAPI.Shipped.txt` 規避；公開 API 簽章變更需經使用者同意的規則維持不變。
- **未啟用**：在報告提醒「未啟用 PackageValidation 與 PublicAPI 分析器，未檢查公開 API 相容性」，不列為阻擋條件。
- **專案檔**：保留既有 `*.csproj` 與 `Directory.Build.props`，不為啟用檢查而修改。
- **回報位置**：在 Developer 結案報告、資源派遣報告或主 Agent 的完成回覆中，擇所使用者寫明檢查結果、未檢查原因或提醒。

## Object Creation 與 Var

- 只在 C# 版本支援時使用 Target-typed `new`，例如 `Type x = new();`。
- `var` 使用以 `.editorconfig` 為準。沒有相關設定時原則上禁用，只在匿名型別或極度複雜的巢狀泛型中使用。

## Types 與 Memory

- 字串比較明確指定比較規則，例如 `StringComparison.OrdinalIgnoreCase`。
- 時間型別遵循專案既有慣例。專案統一使用 `DateTime` 時維持該型別，統一使用 `DateTimeOffset` 時維持該型別。新建程式碼沒有既有慣例時優先使用 `DateTimeOffset`。
- 同一專案內的 `DateTime` 不混用 `Local`、`Utc` 與 `Unspecified`。
- 空字串使用空字串文字 `""`，不使用 `string.Empty`，理由是可讀性。

## Collection Type Selection

依語意選擇最窄的集合介面，不預設使用 `List<T>`。

- Modern .NET 且語言版本支援時，DTO / Response 物件的集合屬性使用 `IReadOnlyList<T> { get; init; }`，搭配集合運算式 `[]` 預設值防止 null。
- Legacy .NET Framework（C# 7.3）使用 `IReadOnlyList<T> { get; private set; }` 搭配建構函式或 `new List<T>()` 初始化，防止 null；不使用 `init` 與集合運算式 `[]`。
- 可修改的聚合根 / Builder 物件使用 `{ get; } = new List<T>();` 或 `ICollection<T> { get; } = new List<T>();`，固定屬性參考並允許元素增減。
- DTO 禁止使用 `List<T> { get; set; }`，避免同時暴露具體型別與可替換屬性。
- 方法參數偏好 `IEnumerable<T>`，需要索引時使用 `IReadOnlyList<T>`，不要求呼叫端傳入 `List<T>`。
- `private` 與 `internal` 方法若不需要替換實作或跨 assembly 的抽象契約，可依 CA1859 回傳實際集合型別，讓編譯器保留具體型別資訊；`public`、`protected` 與提供給外部 assembly 的 `internal` 契約仍使用最窄介面。

## Nullable Value Types 與 NRT

- 對 `Nullable<T>` Value Types 檢查是否有值時，優先使用 `.HasValue`。
- 專案啟用 Nullable Reference Types 時消除所有相關警告。專案未啟用時不強迫開啟。
- NRT 的 `required`、`init` / `set`、禁止假預設值與 null 檢查寫法依 `csharp-nrt` skill 執行，null 檢查統一使用 `is not null`。

## Logging

- 實作日誌時優先使用 `[LoggerMessage]` Attribute 與 Source Generator。未設定 `SkipEnabledCheck = true` 時，產生的實作會在內部檢查 `IsEnabled`，等級不符時不建立 state 也不格式化訊息；但傳入的參數在呼叫前就已求值，參數本身需要昂貴運算時，呼叫端仍以 `IsEnabled` 包住。
- 手寫 `logger.IsEnabled(LogLevel.X)` 包住昂貴運算時，檢查的等級必須與內部 Log 呼叫的等級一致，調整 Log 等級時同步修改。
- `LogInformation()` 等擴充方法的 placeholder 依參數順序對應，與 `{Name}` 的名稱無關；`[LoggerMessage]` 的 placeholder 則以不區分大小寫的名稱對應方法參數。模板要輸出大括號字元時寫成 `{{` 與 `}}`。
- 不以字串串接組訊息（CA2254），使用 placeholder 讓 Logger 在實際寫入時才組字串。
- `appsettings.json` 的 `Logging:LogLevel` 與 `AddFilter()` 的分類名稱可用 `*` 萬用字元，例如 `"*.Services": "Warning"`、`AddFilter("Microsoft.*", LogLevel.Warning)`。
- `Logging:LogLevel` 套用所有 Logger Provider；`Logging:<Provider>:LogLevel`（例如 `Debug`、`EventSource`）只覆寫該 Provider。例外是 Windows EventLog Provider：未設定 `Logging:EventLog:LogLevel` 時不繼承 `Logging:LogLevel`，預設只記錄 `Warning` 以上。
