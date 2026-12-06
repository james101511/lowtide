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

| 方法 | 公式 | 適用 |
| --- | --- | --- |
| 本益比法 | 近 4 季 EPS × 近 5 年本益比的第 25 / 50 / 75 百分位 | 股票；近 4 季 EPS ≤ 0 不計算 |
| 股利法 | 近 5 年平均現金股利 × 16 / 20 / 32（殖利率 6.25% / 5% / 3.125%） | 股票與 ETF；股票 5 年中有 2 年以上沒配息不計算；ETF 未滿 5 年用實際年數平均 |
| 本淨比法 | 每股淨值 × 近 5 年本淨比的第 25 / 50 / 75 百分位 | 股票 |

綜合價位取可用方法的中位數；ETF 只用股利法。現價 ≤ 便宜價為「便宜」，≤ 合理價為「合理偏低」，≤ 昂貴價為「合理偏高」，其餘為「昂貴」。
公式在 [`Sources/LowtideCore/ValuationEngine.swift`](Sources/LowtideCore/ValuationEngine.swift)。

## 每日資料

1. **官方資料**（每次 4 次呼叫）：證交所、櫃買中心 OpenAPI 的全市場收盤價、本益比、本淨比、殖利率。
2. **明細**（FinMind）：每次最多更新 `MAX_REFRESH` 檔（預設 150）。還沒有明細的先做（成交量大的優先），其餘依更新日期輪流。每檔股票約 3 次呼叫，ETF 1 次。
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

- **股票分割未調整**：股利以當年每股金額計算，分割或減資前的股利沒有換算（例如 0050 分割後，股利法會高估）。
- 股利依除權息日所在年份加總；季配、月配的 ETF 以每年合計。
- 只用收盤價，不做盤中即時報價。
- 搜尋支援代號、中文名稱與產業，不支援英文名稱。

## 免責聲明

Lowtide 依公開資料與固定公式計算價位，只描述公式結果，不構成任何投資建議。資料可能延遲或有誤，請以證交所、櫃買中心與公開資訊觀測站公告為準。
