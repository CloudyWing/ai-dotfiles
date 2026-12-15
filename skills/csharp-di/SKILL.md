---
name: csharp-di
description: '.NET 相依性注入規範：Generic Host 的容器建立、服務註冊與自動註冊、生命週期組合（Captive Dependency、根容器解析、範圍驗證、Options 介面選用）、Scope 的建立、內建容器不支援的注入方式與循環依賴、Keyed Services 與 Service Locator 禁令。當註冊服務並選擇生命週期、在註冊 Factory 或背景工作中解析服務、處理循環依賴，或撰寫涉及 DI 容器配置的程式碼時自動套用。'
audience: agent
dispatch: either
policy.allow_implicit_invocation: true
---

# .NET 相依性注入規範

本 Skill 以 `Microsoft.Extensions.DependencyInjection` 內建容器為對象。

## Generic Host

- **禁止**在 Generic Host 應用程式中手動建立 `ServiceCollection` 再 `BuildServiceProvider()`，除非是單元測試場景。手動建立會產生第二個容器，Singleton 服務被重複建立（分析器 ASP0000）。

## 註冊慣例

### 介面與實作分離

- 服務需要抽換實作，或測試需要替身時，以介面為服務型別、具體實作為實作型別註冊。
- 沒有上述需求的服務可直接註冊具體類別，不為註冊而新增介面。

### 多實作註冊

- 同一介面的多個實作，優先使用 **Keyed Services**（.NET 8+）區分。

### 自動註冊

- 需要依慣例掃描 Assembly 自動註冊時，使用 Scrutor 的 `Scan()`。Scrutor 只在 `IServiceCollection` 上加擴充方法，註冊結果仍交給內建容器。
- 禁止自行以 Reflection 撰寫掃描邏輯。下列寫法會在註冊當下漏掉部分 Assembly 或使掃描中斷：
  - `AppDomain.CurrentDomain.GetAssemblies()` 與 `AssemblyLoadContext.Default.Assemblies` 只回傳已載入的 Assembly，尚未用到型別的類別庫不在清單中。漏掉與否取決於程式其他位置是否已用到該類別庫的型別。
  - `Assembly.GetReferencedAssemblies()` 只回傳直接參考、且程式碼實際用到型別的 Assembly。Interface 與實作分屬不同類別庫、主程式只用到 Interface 時，實作所在的類別庫不在清單中。
  - 以 `*.dll` 掃描執行目錄時，原生 DLL 使 `Assembly.LoadFrom()` 拋出 `BadImageFormatException`；發佈為 Single-file 時找不到任何 `.dll`。
  - `Assembly.GetTypes()` 遇到任一型別載入失敗就拋出 `ReflectionTypeLoadException`。
- 確認專案沒有 Trimming 或 Native AOT 需求。Assembly 掃描依賴 Reflection，有這兩項需求時改用手動註冊或 Source Generator 類型的方案。

## 生命週期

### Captive Dependency

主服務相依的服務生命週期比主服務短時，相依服務會被主服務持有，實際存活期間延長到與主服務相同。

- **禁止** Singleton 服務以建構式相依 Scoped 服務。未啟用範圍驗證時解析不會失敗，Scoped 服務會變成跨 Request 共用的單一實例，Scope 結束時也不會被 Dispose。
- 留意 Singleton 持有的 Transient 服務只會建立一次。使用端需要每次取得新實例時，依「Scope 的建立」在使用當下解析。
- 允許 Scoped 服務相依 Transient 服務。Transient 服務跟著存活到 Scope 結束。

### 範圍驗證

- 保留 `ValidateScopes` 與 `ValidateOnBuild` 的預設值，不關閉。`Host.CreateApplicationBuilder()` 與 `WebApplication.CreateBuilder()` 只在 Development 環境預設啟用兩者。Production 環境出現 Captive Dependency 或從根容器解析 Scoped 服務時不會拋出例外，只會取得非預期的實例。
- 開啟 `ValidateScopes` 與 `ValidateOnBuild`，以 `ServiceProviderOptions` 把兩者設為 `true`。適用於單元測試，以及不使用 Generic Host 而自行呼叫 `BuildServiceProvider()` 的程式。
- `ValidateOnBuild` 只檢查建構式的相依關係，註冊 Factory 內部的解析與 Open Generic 註冊不在檢查範圍內。Factory 內解析的服務，依「Captive Dependency」與「根容器」自行確認生命週期。

### 根容器

- Singleton 服務、`BackgroundService` 與 `AddSingleton()` 的 Factory 取得的 `IServiceProvider` 是根容器。從根容器直接解析 Scoped 服務等同 Captive Dependency。未啟用驗證時每次取得同一個實例，直到根容器 Dispose 才被 Dispose。
- 禁止在 Singleton 中從根容器重複解析實作 `IDisposable` 的 Transient 服務。根容器會持有每一個實例直到自身 Dispose；依「Scope 的建立」在 Scope 內解析，Scope 結束時這些實例一併被 Dispose。

### Options 介面的選用

`IOptionsSnapshot<T>` 註冊為 Scoped，`IOptions<T>` 與 `IOptionsMonitor<T>` 註冊為 Singleton。

| 服務的生命週期 | 需要反映設定更新 | 使用的介面 |
| --- | --- | --- |
| Scoped 或 Transient | 是 | `IOptionsSnapshot<T>` |
| Singleton | 是 | `IOptionsMonitor<T>`，在使用時才讀取 `CurrentValue` |
| 任一 | 否 | `IOptions<T>` |

- **禁止**在 `AddSingleton()` 的 Factory 或 Singleton 服務中解析 `IOptionsSnapshot<T>`，這是從根容器解析 Scoped 服務。服務可以註冊為 Scoped 時，改用 `AddScoped()` 的 Factory。
- 把 `IOptionsMonitor<T>` 本身傳入需要反映設定更新的 Singleton 服務。Singleton 的 Factory 讀取 `CurrentValue` 後把值傳給建構式時，設定會固定在建立當下的值。

## Scope 的建立

- 注入 `IServiceScopeFactory` 建立 Scope。適用於在 Singleton 服務、`BackgroundService` 或背景執行的工作中，取得 Scoped 服務，或取得每次使用都要是新實例的 Transient 服務。每個工作單位以 `CreateScope()` 或 `CreateAsyncScope()` 建立 Scope，並以 `using` 或 `await using` 釋放。背景工作使用 EF Core 時，另依 `csharp-background-service` skill「Scoped 服務存取」。
- 禁止把 Scoped 或 Transient 服務注入的 `IServiceProvider` 交給背景執行。這個 `IServiceProvider` 屬於解析該服務時所在的 Scope（ASP.NET Core 為 Request Scope），Scope 結束後呼叫 `CreateScope()` 會拋出 `ObjectDisposedException`。背景執行一律以 `IServiceScopeFactory` 建立 Scope。

## 內建容器不支援的注入方式

- 把類別需要的服務宣告在建構式參數。內建容器只做 Constructor Injection；框架自行建立、不經內建容器建構式注入的型別（如 Blazor 元件的 `[Inject]`）依該框架的注入方式。
  - 禁止在一般類別的 Property 加上 `[Inject]` 來取得服務，內建容器不會設值。`[Inject]` 只由 Blazor 在建立元件時處理。
  - 禁止以 C# 11 的 `required` 成員接收服務。內建容器不設定 `required` 成員，解析時也不拋出例外，Property 維持 `null`。
- 自行註冊需要的 `Lazy<T>` 與 `Func<T>`，例如 `services.AddScoped(sp => new Lazy<OrderService>(() => sp.GetRequiredService<OrderService>()))`。內建容器不支援兩者的自動解析，未註冊時建構式注入會拋出 `InvalidOperationException`。

## 循環依賴

- 調整設計來打斷循環，例如拆出共同相依的服務，或改變職責歸屬。兩個服務以建構式互相相依時，內建容器在解析時拋出 `InvalidOperationException`（A circular dependency was detected）。
- **禁止**以註冊 Factory 手動設定 Property 來打斷循環。Factory 內解析對方時會再次執行同一個 Factory。Scoped 形成 Deadlock，Singleton 同樣停住不動，Transient 使執行緒持續增加，三者都不拋出例外。
- 使用 `Lazy<T>` 處理無法立即調整設計的循環，讓其中一方延後解析對方。`Lazy<T>` 依「內建容器不支援的注入方式」自行註冊。相依關係仍出現在建構式上，在 `Value` 被讀取前不觸發循環。

## 禁止模式

- **Service Locator**：禁止在業務邏輯中直接呼叫 `IServiceProvider.GetService<T>()`。服務應透過建構式注入，而非在方法內自行解析。允許的例外有兩種。一是註冊 Factory 與專責建立物件的工廠類別內的解析，取得的 `IServiceProvider` 依「根容器」確認。二是依「Scope 的建立」以 `IServiceScopeFactory` 建立的 Scope 內的解析。
