---
name: csharp-nunit
description: 'C# NUnit 測試規範：測試專案與方法命名、AAA 排版、資料驅動、多重斷言、非同步例外驗證的宣告方式與測試接縫。當撰寫或修改 C# 單元測試時自動套用。'
audience: agent
dispatch: either
policy.allow_implicit_invocation: true
---

# NUnit 單元測試最佳實踐

測試框架使用 NUnit + NSubstitute。測試專案遵循 `[ProjectName].Tests` 命名慣例，測試類別與被測試類別完全對應，例如 `Calculator` 對應 `CalculatorTests`。

## 測試結構 (Structure)

- 嚴格遵守 **Arrange-Act-Assert (AAA)** 模式，三個區塊間應空一行以利閱讀，不加 `// Arrange`、`// Act`、`// Assert` 等區塊注釋。
- 測試方法命名遵循 `[UnitOfWork]_[StateUnderTest]_[ExpectedBehavior]` 格式（例如 `Calculate_InvalidInput_ThrowsArgumentException`）。
- 若需共用上下文，優先使用 `[SetUp]` 與 `[TearDown]`。

## 資料驅動測試 (Data-Driven Tests)

- 當測試邏輯相同但輸入輸出不同的大量相似情境時，必須使用資料驅動標籤（`[TestCase]`、`[TestCaseSource]`、`[Values]`）。

## 斷言 (Assertions)

- 多重斷言：當單一測試包含多個 Assert 驗證時，優先使用 `using (Assert.EnterMultipleScope())`。
- 若專案有引進並偏好使用 FluentAssertions 或 Shouldly，則全面改用 Fluent API (例如 `result.Should().BeTrue()`)。

## 非同步測試

- 方法本體含 `await` 的非同步測試宣告為 `async Task`，方法名稱以 `Async` 結尾。
- **非同步例外驗證**：使用 `Assert.ThrowsAsync<T>()`，`Assert.CatchAsync<T>()` 與 `Assert.DoesNotThrowAsync()` 的寫法相同。三者的回傳型別依 NUnit 主版號而異，版本以測試專案 `PackageReference` 的 `NUnit` 版本為準。
  - **NUnit 5.x**：`ThrowsAsync` 與 `CatchAsync` 回傳 `Task<TActual>`，`DoesNotThrowAsync` 回傳 `Task`。呼叫時一律 `await`，測試方法宣告為 `async Task`。漏寫 `await` 時，lambda 在丟出例外前只要經過一次尚未完成的等待（I/O、`Task.Delay`、`Task.Yield`），斷言失敗就不會反映在測試結果，測試照樣通過；lambda 全程同步完成時才會失敗，因此「把例外型別改錯後測試會失敗」不能證明其他呼叫處有效。編譯器警告 CS4014 會標出漏寫的 `await`，不以 `NoWarn` 或 `#pragma` 抑制。
  - **NUnit 4.x**：回傳攔截到的例外，呼叫本身會等待 lambda 執行完畢。測試方法本體沒有其他 `await` 時，宣告為 `public void` 並去掉方法名結尾的 `Async` 後綴。本體沒有 `await` 的 `async Task` 方法屬 C# 編譯器警告 CS1998 的情境，只會多產生一個不需要的狀態機。

NUnit 5.x 範例如下：

```csharp
[Test]
public async Task GetOrderAsync_NotFound_ThrowsKeyNotFoundExceptionAsync() {
    IOrderRepository repo = Substitute.For<IOrderRepository>();
    repo.GetByIdAsync(Arg.Any<int>()).Returns((Order?)null);
    OrderService sut = new(repo);

    await Assert.ThrowsAsync<KeyNotFoundException>(
        async () => await sut.GetOrderAsync(99)
    );
}
```

NUnit 4.x 範例如下：

```csharp
[Test]
public void GetOrderAsync_NotFound_ThrowsKeyNotFoundException() {
    IOrderRepository repo = Substitute.For<IOrderRepository>();
    repo.GetByIdAsync(Arg.Any<int>()).Returns((Order?)null);
    OrderService sut = new(repo);

    Assert.ThrowsAsync<KeyNotFoundException>(
        async () => await sut.GetOrderAsync(99)
    );
}
```

## 反模式與測試接縫

- **Tautological assertion**：禁止以與被測實作相同的方式重新計算期望值。若測試與實作共享同一演算法、查詢或轉換流程，該斷言依構造必然通過，無法捕捉同一錯誤。
- **測試接縫需先議定**：未經需求或設計議定的 Interface、Adapter、時間來源、資料來源或其他測試接縫不自行新增。先確認接縫的責任與驗收價值，再撰寫測試。
