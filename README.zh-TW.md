# Friday

[English](./README.md) · **繁體中文**

> **摘要**：Friday 是可受版本控管的共享專案基線（shared project baseline）；個人層不在這裡。
> 先以 `--check` 預覽，再安裝封閉式的 allowlist。衝突絕不覆寫，現有專案需經
> 人工審查後調和。

## 採用 Friday 之前

- **適合誰。** 想把一套經過審查、專案範圍內的 baseline（Git 政策、guard、Git skills）複製進自己的
  repository，並願意把每次更新當成 pull request 來審查的開發者或團隊。它不是放個人 Skills 的地方。
- **兩條路徑。** *使用 `ShenYo/Friday` 的 release*（預設）：安裝最新的 release，之後的 release 以
  pull request 收取；見[選擇路徑](./ADOPTING.zh-TW.md#選擇路徑)。*Fork 並發行自己的 release*（進階）：
  見[從 fork 發行 release](./ADOPTING.zh-TW.md#從-fork-發行-release)。
- **支援範圍。** 以 macOS 與 Claude Code 為先。Codex 尚待處理。不支援 Linux 與 Windows
  （[#124](https://github.com/ShenYo/Friday/issues/124)）：PR 的 CI 在 ubuntu 上執行測試套件；merge 後，
  以及 PR 改到 payload（Markdown 除外）、`bin/` 或 `install.sh` 時，也會在 macOS 上執行。
- **先備條件。** Git、Bash 與 `jq`（`friday-propagate` 另需 `gh`，須已登入且對每個 consumer 有 push 權限，用來開 pull request；`agy` hook adapter 另需 `mktemp`、`perl` 與 `sleep`，任一必要工具缺漏時會拒絕所有 `agy` `run_command`）。macOS
  的測試用內建的 Bash 3.2 執行，ubuntu 的用 Bash 5。
- **你可以依賴什麼。** release 的版本號是 `vMAJOR.MINOR.PATCH`，但這不是嚴格的 semantic versioning：任何改動 consumer
  自有 seed 的 release（PATCH 也一樣）都需要手動修改，其 Seed changes 段落會告訴你怎麼改（[規則](./docs/releases.md#releases)，英文）。自 `v1.2.0` 起，每個改動 consumer 自有 seed 的 release，其 changelog 條目都附有遷移說明
  （[Seed changes](./CHANGELOG.md#seed-changes)，英文）；CI 以 `bin/friday-seed-check` 強制檢查。
  沒有任何回應時間的承諾，Friday 由一個人維護。

Friday 是一套可攜式、經過審查的共享專案基線（baseline）。它會把專案範圍內的政策、Git
skills、共用的暫存檔規範，以及 Claude/Codex 的 guard 接線，複製進消費端（consumer）
repository，而不依賴開發者個人的 home 目錄、個人 Skills 或 vendor 工作流程。

它同時處理三個限制：封閉式 allowlist 讓 bootstrap 維持衝突安全（conflict-safe）；
以複製方式交付內容讓 baseline 保持可攜且可審查；既有消費端的變更則停留在經審查的
調和（reconciliation）邊界之後，而不會變成自動更新。開發者的個人層不屬於這裡：
請勿將個人的 Skills、settings 或其他依賴個人 home 目錄的內容，放進 Friday 的專案契約中。
可攜的成果應該放在專案自己管控的文件、測試或自動化裡；輔助工具可以協助操作者，
但沒有任何消費端被允許把這些輔助工具當成 bootstrap 或滿足 Friday 契約的前提。

Friday 是怎麼走到現在的，記錄在 [`docs/history.md`](./docs/history.md)（英文）：有日期的
決策與事故、實測記錄與近期進度。本 README 只描述現在。

## 何時該使用 Friday

| 情境 | Friday 的角色 | 該怎麼做 |
| --- | --- | --- |
| 全新的 Git repository | Bootstrap 經審查的 baseline | 先 Preview，安裝最新的 release，然後再 Preview 一次。 |
| 既有專案 | 取走 managed core，保留專案自己的檔案 | 執行 `--managed-only`，然後在一次經審查的變更中，以人工調和列出的 seeds。 |
| 個人 Skills 或偏好 | 讓個人範圍維持個人 | 留在你的個人層；不要把它推進 Friday。 |
| 專案特有的政策或檢查 | 保留消費端的所有權 | 在審查過共享 baseline 之後，再新增消費端 overlay。 |

## 現況（2026-12-29）

> **摘要**：managed core 現為二十七檔，最新 release 是 v1.13.0（2026-12-29）：guard 會拒絕
> `gh repo edit`，agent 必讀的 Git 規則縮短到約三分之一，既有專案導入時每一步都有指令。每個 consumer 在自己的
> `.friday-lock.json` 記錄上次同步的 release；release 改了 managed-core 檔案時，`friday-propagate` 會在落後的 consumer 各開一個 sync PR。已知限制：只有一位維護者、
> 兩個 consumer 都是維護者自己的私有 repository、新機器安裝尚未由獨立採用者 replay、
> external-runtime 收尾，以及 managed-core 更新 bot。

已就位：

- managed core：27 個檔案，列在 [`bin/managed-core.txt`](./bin/managed-core.txt)。
  `v1.0.0`（2026-10-25）發行了前 14 個，`.agents/bin/setup.sh` 是第 15 個，`.agents/hooks/guard-protected-paths.sh` 是第 16 個，`github-pr-verify` 是第 17 個，`.agents/bin/check-auto-merge` 是第 18 個，`.agents/docs/dispatch.md` 是第 19 個，`.agents/hooks/agy-pretool-adapter.sh` 是第 20 個，`.agents/model-routing.md`、`.agents/skills/git/github-pr-verify/agents/openai.yaml` 與 `.github/workflows/secret-scan.yml` 是第 21 到 23 個。第 24、25 個是 `.agents/bin/friday-check` 與 `.agents/bin/friday-sync`，讓 consumer 自己檢查並取得 release。第 26、27 個是 `.agents/docs/git-guideline/pull-requests.md` 與 `enforcement.md`，從 Git safety boundary 拆出。
- 已發行 `v1.0.0` 與 `v1.0.1`（2026-10-25），`v1.1.0` 與 `v1.1.1`（2026-10-26）、`v1.1.2`（2026-11-03）、`v1.1.3`（2026-11-04），
  `v1.1.4`（2026-11-10），`v1.2.0`（2026-11-11），`v1.3.0`（2026-11-13），`v1.4.0`（2026-11-22），`v1.5.0`（2026-11-25），`v1.6.0`（2026-11-27），`v1.7.0`（2026-12-08），`v1.8.0`（2026-12-18），`v1.9.0`（2026-12-23），`v1.10.0`（2026-12-23），`v1.11.0`（2026-12-25），`v1.12.0`（2026-12-27），以及 `v1.13.0`（2026-12-29）：
  `v1.1.0` 帶來 `.agents/bin/setup.sh`、`CLAUDE.md` seed 與以 release 為準的安裝（`install.sh` 安裝 release，而不是 checkout）。
  consumer 只以 release 接收 managed core（見 [發行版本（Releases）](./docs/releases.md#releases)）。
  `v1.2.0` 把 protected-paths guard 與 `github-pr-verify` 收進 managed core。`v1.3.0` 讓該 guard 跟著 Bash 指令裡的 `cd` 與 `pushd`。
  `v1.4.0` 新增 `friday-behind.yml` seed workflow，consumer 落後時會在其 repository 開一個 issue。
  `v1.5.0` 補強 protected-paths guard（更多寫入寫法、續行），並新增 default branch 的 ruleset seed。
  `v1.6.0` 讓 agent 的 auto-merge 受新的 `.agents/bin/check-auto-merge` 把關，新增 `.agents/auto-merge` 退出用的 seed，
  並讓 protected-paths 掃描對很長的 clause 維持線性。`v1.7.0` 新增 `agy` `run_command` guard adapter、含 model 表 seed 的 dispatch tier，
  讓 `setup.sh` 可在 linked worktree 執行，以及 `create-pr` 的摘要與風險指引。`v1.8.0` 讓 consumer self-check 驗證 `agy` hook 接線、讓 `friday-propagate` 將每個缺少的 seed 提供一次、把 CI 測試與 `friday-behind.yml` seed 改為只在 macOS 執行，並在 architecture 文件補充變更與 seed 如何抵達 consumer 的概覽。`v1.9.0` 把 secret-scan workflow、model 表與一個 Skill 檔案收進 managed core，新增 `.gitleaks.toml` seed，讓 agent 一律先以 draft 開 pull request，把 handoff 改為每個 task 一個檔案，並讓 push Skill 不再因使用者指名就 force push 或刪除 remote ref。`v1.10.0` 補上 collaborative-Git guard 與 `pre-commit` 的漏洞（`gh` 與 subcommand 之間的 flag、很長的指令、讀不到的檔名），並讓使用者可以在自己的終端機刪除 remote ref。`v1.11.0` 新增 `.agents/bin/friday-check` 與 `.agents/bin/friday-sync`，移除每週執行的 `friday-behind.yml` seed，讓 Claude Code 在 Git 可復原的刪除前先詢問，並補上 collaborative-Git guard 與 secret scan 更多漏看的情況。`v1.12.0` 讓該 guard 拒絕更多常見寫法，讓 `check-auto-merge` 可搭配 `gh` 2.108，並讓 self-check 在忙碌的機器上不再誤判。`v1.13.0` 讓該 guard 拒絕 `gh repo edit`，並放行唯讀 `git` 指令後面一般文字裡的「clean」，把 Git 規則拆成一頁短的和兩頁需要時才讀的，並為導入的每一步提供指令。
- 每個 consumer 在自己的 `.friday-lock.json` 記錄上次同步的 release。release 改了 managed-core 檔案時，
  `friday-propagate` 會在每個落後的 consumer 開一個 sync PR，並把該 consumer 缺少的 seed 各提供一次；
  `friday-lock check` 回報 consumer 自己的狀態，本 README 不追蹤。被提供時 `.agents/hooks.json` 與
  `.gitleaks.toml` 必須保留，因為 self-check 與 secret scan 需要它們（見 [Seeds lag by design](./docs/architecture.md#seeds-lag-by-design)）。
- `main` 上要求 CI：ubuntu 上的測試、shellcheck 與 gitleaks
  （[`ci.yml`](./.github/workflows/ci.yml)）。

已知限制與待辦：

- 只有一位維護者；維護者身故後由 GitHub successor 接手，人選尚未設定（見[生命週期治理](./docs/releases.md#lifecycle-governance-b06)）。
- 目前只有維護者自己的兩個私有 repository（`pet_care` 與 Finance）採用；還沒有第三個 consumer。
- 新機器安裝尚未由獨立的採用者 replay 過。
- External-runtime 的收尾：Codex 僅有有限的量測（Codex 0.166.0 hook probes），尚未跨各 consumer 安裝與版本驗證；Friday 尚未驗證 Gemini CLI 與 Antigravity IDE（2.36.0）行為；`agy` CLI（`1.5.20`–`1.5.25`）會載入 `AGENTS.md` 與 `.agents/AGENTS.md` 並找得到 `.agents/skills/` 下的專案 Skills，在 `1.5.25` 上並透過 `.agents/hooks.json` 與 `.agents/hooks/agy-pretool-adapter.sh` 將 `run_command` 接到兩支專案 guard（只涵蓋 `run_command`，其他所有 `agy` 工具——包含任何會傳送輸入給執行中指令的工具——皆未涵蓋；在 `1.5.25` 上，任何在印出合法 JSON 前發生的 hook 失敗，例如 `.agents/hooks.json` 遺失／無效、launcher shell 失敗，或在負載下超過 `agy` 的 30 秒 hook 逾時，仍會 fail open）。
- managed-core 更新 bot，讓 Friday 發行時自動向 consumer 開 pull request：
  [ShenYo/Friday#7](https://github.com/ShenYo/Friday/issues/7)。

把更廣的工作歸在一起的 agent-platform epic 是
[ShenYo/Friday#10](https://github.com/ShenYo/Friday/issues/10)；上面沒有自己連結的項目，
目前沒有 open issue。

## 快速開始

```sh
git clone https://github.com/ShenYo/Friday.git ~/.Friday   # 只需一次
git init my-project
bash ~/.Friday/install.sh --check my-project               # 預覽；不寫入任何東西
bash ~/.Friday/install.sh my-project                       # 最新的 release
```

這會把最新的 release 安裝進一個空 repository。已經有自己檔案的專案，改用 `--managed-only`。
每個步驟、之後要執行的檢查，以及 clone 消費端之後該做什麼，都在
[採用 Friday](./ADOPTING.zh-TW.md)。

`~/.Friday` 只是慣例，不是必要條件：`install.sh`、`bin/friday-lock` 與 `bin/friday-propagate` 都從自己所在的
位置找到 kit，所以 clone 到任何位置都行。不過 `friday-propagate` 寫的 pull request 內文會叫 reviewer 執行
`bash ~/.Friday/bin/friday-lock check .`，請把那裡換成你自己的路徑。

## 文件

除了採用指南有繁體中文版之外，其餘文件只有英文版，每份都以中文摘要開頭。

| 文件 | 何時閱讀 |
| --- | --- |
| [採用 Friday](./ADOPTING.zh-TW.md)（[English](./ADOPTING.md)） | 要把 Friday 裝進新專案或既有專案、clone 消費端之後要設定、或要在已完成 bootstrap 的專案中啟動 agent。 |
| [Architecture](./docs/architecture.md)（英文） | 想知道 payload 包含什麼、哪些檔案歸消費端、哪些歸 Friday，或為什麼這樣設計。 |
| [Updating consumers](./docs/updating-consumers.md)（英文） | 消費端落後某個 release、想查看某個消費端的狀態，或要把變更帶到各個消費端。 |
| [Safety](./docs/safety.md)（英文） | 想知道 guard 拒絕什麼、在哪裡停止、Friday 如何保護自己的 branch，或如何復原。 |
| [Releases and lifecycle](./docs/releases.md)（英文） | 要發行 release，或想了解 lock、版本規則與誰在維護 Friday。 |
| [Verification and tests](./docs/verification.md)（英文） | 想用測試套件證明一項變更。 |
| [History](./docs/history.md)（英文） | 想看目前規則背後有日期的決策、事故與實測記錄。 |
| [Changelog](./CHANGELOG.md)（英文） | 想看某個 release 的 release note。 |
