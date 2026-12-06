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
  stocks/<代號>.json 單檔明細：季 EPS、年度股利、5 年本益比 / 本淨比分布
  meta.json         資料日期與批次狀態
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

1. **官方資料**（每次 4 次呼叫）：證交所、櫃買中心 OpenAPI 的全市場收盤價、本益比、本淨比、殖利率。
2. **明細**（FinMind）：每次最多更新 `MAX_REFRESH` 檔（預設 150）。還沒有明細的先做（成交量大的優先），其餘依更新日期輪流。每檔約 3 次呼叫（ETF 會多抓 5 年股價）。可用 `REFRESH_CODES=2330,0050` 指定優先更新的代號。
3. 算出每檔合理價，寫出 `data/`。

### 第一次回補

全市場約 2,300 檔，第一次要分多次才能補齊：到 **Actions → Daily data → Run workflow**，可調整 `max_refresh`。額度不夠時批次會自動停下，已完成的部分會保留。

### FinMind token（建議）

不填也能跑，但額度較低。到 [FinMind](https://finmindtrade.com/) 註冊取得 token 後，放到 repo 的 **Settings → Secrets and variables → Actions → New repository secret**，名稱 `FINMIND_TOKEN`。**不要把 token 寫進程式碼**。

## 本機開發

```bash
swift test                                  # 合理價公式測試
MAX_REFRESH=20 swift run lowtide-batch      # 抓資料到 data/，更新 20 檔明細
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
- 只用收盤價，不做盤中即時報價。
- 搜尋支援代號、中文名稱與產業，不支援英文名稱。

## 免責聲明

Lowtide 依公開資料與固定公式計算價位，只描述公式結果，不構成任何投資建議。資料可能延遲或有誤，請以證交所、櫃買中心與公開資訊觀測站公告為準。
