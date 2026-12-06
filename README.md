# Lowtide

> 潮水退去，才看得到被低估的好公司。

Lowtide 是一個台股與 ETF 的合理價工具（iPhone + Mac，SwiftUI）。搜尋任一檔上市櫃股票或 ETF，就能看到收盤價、近 8 季 EPS、近 10 年股利，以及用三種方法算出的便宜 / 合理 / 昂貴價；也能用條件篩出可能被低估的標的。

不用伺服器、不用資料庫：GitHub Actions 每個交易日跑一次批次，把資料算好寫成 JSON 存回這個 repo，App 只下載這些 JSON。

## 專案結構

```
Package.swift
Sources/
  LowtideCore/      共用：資料模型、合理價公式（App 與批次都用這一份）
  LowtideBatch/     每日批次命令列程式
Tests/
  LowtideCoreTests/ 合理價公式的單元測試
App/
  Lowtide.xcodeproj SwiftUI App（iPhone、Mac）
  Lowtide/          App 原始碼
data/               每日批次產生的 JSON（請勿手動修改）
  stocks.json       全市場摘要：價格、本益比、殖利率、合理價
  stocks/<代號>.json 單檔明細：季 EPS、年度股利、5 年本益比 / 本淨比 / 殖利率分布
  meta.json         資料日期與批次狀態
  history/          官方全市場歷史（每週取樣的倍數、ETF 收盤價、除權息）
.github/workflows/
  daily-data.yml    平日 17:30（台灣時間）執行每日批次並 commit 資料
  ci.yml            push 時跑測試
```

## 合理價怎麼算

三種方法都是「基礎數字 × 這檔股票自己近 5 年的倍數分布（25 / 50 / 75 百分位）」：

| 方法 | 公式 | 不計算的情況 |
| --- | --- | --- |
| 本益比法 | 近 4 季 EPS × 近 5 年本益比 | ETF；EPS ≤ 0；目前本益比 > 100（EPS 太小）；本益比 75 ÷ 25 百分位 > 2.5（景氣循環股） |
| 股利法 | 近 12 個月現金股利 × (100 ÷ 近 5 年殖利率 75 / 50 / 25 百分位) | 股票近 5 年有 2 年以上沒配息；殖利率 75 ÷ 25 百分位 > 2.5（配息不穩） |
| 本淨比法 | 每股淨值 × 近 5 年本淨比 | ETF |

- 綜合價位取可用方法的中位數；ETF 只用股利法。
- 各方法合理價最高 ÷ 最低超過 2.5 倍時標為「**估值分歧**」，不列入低於合理價的排行與篩選。
- 股利法的近 12 個月股利不超過近 3 年平均 × 1.3，避免一時暴增的配息讓價位虛高。
- 殖利率歷史：股票用 FinMind 每日殖利率；ETF 用 5 年股價與配息自行計算，並自動偵測股票分割（例如 0050 在 2025-06-18 1 拆 4）調整歷史股利。
- 標籤：現價 ≤ 便宜價為「便宜」，≤ 合理價為「合理偏低」，≤ 昂貴價為「合理偏高」，其餘為「昂貴」。

公式在 [`Sources/LowtideCore/ValuationEngine.swift`](Sources/LowtideCore/ValuationEngine.swift)。

## 每日資料

全部使用證交所、櫃買中心的**全市場**資料（一次呼叫就是全市場），不需要逐檔抓：

| 資料 | 來源 | 用途 |
| --- | --- | --- |
| 當日收盤價、本益比、本淨比、殖利率 | 證交所、櫃買中心 OpenAPI | 現價、今日倍數 |
| 5 年本益比、本淨比、殖利率（每週取樣） | 證交所 `BWIBBU_d`、櫃買中心 `peQryDate` | 倍數的百分位 |
| 5 年 ETF 收盤價（每週取樣） | 證交所 `MI_INDEX`、櫃買中心 `dailyQuotes` | ETF 殖利率歷史、偵測分割 |
| 10 年除權息 | 證交所 `TWT49U`、櫃買中心 `exDailyQ` | 股利表、配息穩定度 |
| 季 EPS | FinMind（每檔 1 次，慢慢補） | 只用於個股頁圖表，不影響估值 |

歷史存在 `data/history/`。第一次執行會補齊約 260 週（約 1 小時，證交所需間隔幾秒避免被封鎖），之後每天只需幾分鐘。

本益比法的 EPS 直接用「收盤價 ÷ 官方本益比」，股票的股利法用官方公布的每股現金股利，所以估值不依賴 FinMind。

### FinMind token（選用）

只影響 EPS 圖表補齊的速度。有 token 時放到 repo 的 **Settings → Secrets and variables → Actions**，名稱 `FINMIND_TOKEN`。**不要把 token 寫進程式碼**。

## 本機開發

```bash
swift test                                  # 合理價公式測試
HISTORY_BUDGET=4 MAX_REFRESH=3 swift run lowtide-batch   # 抓 4 週歷史、3 檔 EPS 試跑
```

App：用 Xcode 16 打開 `App/Lowtide.xcodeproj`，目標選 **My Mac** 直接執行。

要裝到 iPhone：

1. Xcode → Settings → Components 安裝 iOS 平台。
2. 在專案的 Signing & Capabilities 選你的 Apple ID（Personal Team）。
3. 免費帳號安裝的 App 約 7 天後要從 Xcode 重新安裝一次。

自選股存在裝置上，可在「自選」分頁匯出 / 匯入 JSON，在 iPhone 與 Mac 之間搬移。

## 已知限制

- **股票的分割、減資未調整**：ETF 會自動偵測分割；股票的近 12 個月股利若跨過分割或減資會失真（台股少見）。
- 高配息 ETF（例如不動產、高股息）的配息可能含收益平準金或資本返還，股利法只比較它自己的殖利率歷史。
- 股利依除權息日所在年份加總；季配、月配的 ETF 以每年合計。
- 證交所的除權息資料沒有拆開「權息」（同時配股配息）的金額，股利表會把整筆列為現金股利；股票的股利法用官方每股股利，不受影響。
- 只用收盤價，不做盤中即時報價。
- 搜尋支援代號、中文名稱與產業，不支援英文名稱。

## 免責聲明

Lowtide 依公開資料與固定公式計算價位，只描述公式結果，不構成任何投資建議。資料可能延遲或有誤，請以證交所、櫃買中心與公開資訊觀測站公告為準。
