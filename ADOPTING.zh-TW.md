# 採用 Friday

> **摘要**：`install.sh` 預設安裝最新的 release，不是這個 checkout 目前的內容；
> 新專案用 `install.sh`，既有專案用 `--managed-only` 只拿 managed core、seeds 留給專案自己
> 調和；clone 之後執行 `setup.sh`；之後由你自己（採用者）在更新過的 checkout 執行 `friday-propagate` 開 pull request，upstream 不會替你開。

## 選擇路徑

- **使用 `ShenYo/Friday` 的 release（預設）。** 除了 upstream repository 之外你什麼都不需要：clone
  它，`install.sh` 會安裝它 `origin` 上最高的 annotated release tag。之後的 release 以 pull request 抵達你的專案，
  而 pull request 是你自己開的：更新你的 Friday checkout，再執行 `friday-propagate`（見
  [持續保持最新](#持續保持最新)）；upstream 不會在你的 repository 開 pull request。改動 seed 的 release
  會在它的 changelog 條目中說明（[Seed changes](./CHANGELOG.md#seed-changes)，英文）。除了 fork
  那一節，以下都是針對這條路徑寫的。
- **Fork 並發行自己的 release（進階）。** 安裝程式安裝的是 release，絕不是 checkout，所以 fork 必須自己在
  `main` 上建立形如 `vMAJOR.MINOR.PATCH` 的 annotated tag，並推到 fork 的 `origin`。producer slug
  設定在 `bin/friday-lock`，只對該修改之後發行的 release 生效，所以第一個 fork release 要在第一次安裝
  consumer 之前發行。步驟見[從 fork 發行 release](#從-fork-發行-release)。

兩種入口。空 repository 只要幾個指令；既有專案需要一次判斷，而這份文件之所以存在，
就是因為那個判斷從來沒有被寫下來。

## 先備條件

先備條件是 Git、Bash 與 `jq`；`friday-propagate` 另需 `gh`，且須已登入，並對每個 consumer 有 push 權限；`agy` hook adapter 另需 `mktemp`、`perl` 與 `sleep`（若缺少 `jq`、`git`、`bash`、`mktemp`、`perl` 或 `sleep` 任一項，所有 `agy` `run_command` 皆會被拒絕）。要取得之後 release 的 consumer 需要帶有 `main` branch 的 `origin` remote。`.agents/bin/setup.sh` 與 `CLAUDE.md` seed 從 `v1.1.0` 起才附帶；更早的 release
（`v1.0.0`、`v1.0.1`）兩者都沒有，它的安裝程式自己為 clone 接線，從這類 release 安裝的專案也沒有 `setup.sh`
可在 clone 之後執行（那裡全新 clone 缺少的是 `git config core.hooksPath .agents/githooks`）。安裝程式是本機
Friday checkout 裡的一支腳本；還沒有的話，一行就能取得（路徑只是慣例，不是必要條件：腳本會從自己所在的位置找到 kit）：

```sh
git clone https://github.com/ShenYo/Friday.git ~/.Friday
```

本頁的指令以 Bash 為準。終端機若使用 zsh（macOS 的預設），請先執行 `bash`：互動模式的 zsh 不會把 `#` 當成註解的開頭。

那個 checkout 是開發用 checkout，常常停在 feature branch 上或有未提交的修改，所以 `install.sh`
絕不安裝它手上的內容。它安裝的是一個 release：`origin` 上最高的 annotated tag `vX.Y.Z`，挑選與檢查的方式與
`friday-propagate` 相同（在 `origin` 上是同一個 tag object，且可從 `main` 到達）。它會匯出該 release
的 tree，並在其上執行該 release 自己的 `install.sh`，因此裝進去的內容不受 checkout 現況影響。
lock 記錄的是 release 的 tag，以及該 release 中最後一次修改 `payload/` 的 commit；它可能和安裝時印出的 release commit 不同。`--working-tree` 則照原樣安裝這個 checkout，會附上警告，
只供開發 Friday 本身使用。

## 空 repository

```sh
FRIDAY=~/.Friday
TARGET=<你的新 repo>

git -C "$TARGET" init

bash "$FRIDAY/install.sh" --check "$TARGET"   # 預覽，不寫入任何東西
bash "$FRIDAY/install.sh" "$TARGET"           # origin 上最高的 release
bash "$FRIDAY/install.sh" --check "$TARGET"   # 每個檔案行都應該是 IDENTICAL
```

要釘選某個 release 而不是取 `origin` 上最高的，在安裝指令加上 `--release vX.Y.Z`。沒有合格的 release 時
（`origin` 上沒有或讀不到，或 `origin` 上最高的 release 不在這個 checkout、不是 annotated、或不在
`main` 上），安裝會拒絕，並說明怎麼 fetch 或建立一個；它不會寫入任何東西。

安裝最後會執行 payload 自己的 self-check，因此 runtime 接線出錯時會在當下就失敗，
而不是等到有人真正依賴那個邊界時才出事。

然後驗證，而不是假設。`FRIDAY_TREE` 讓 `friday-lock` 讀 release 本身，所以這是拿專案的位元組對照那個 release；
單純的 `friday-lock check` 讀的是 Friday checkout 的 working tree，在開發用 checkout 上它比 release 新，
會對一個正確的安裝回報 `behind`：

```sh
# vX.Y.Z 是安裝輸出第一行 "release: vX.Y.Z (commit ...)" 的 tag
FRIDAY_TREE=vX.Y.Z bash "$FRIDAY/bin/friday-lock" check "$TARGET"   # 預期：status: in sync
(cd "$TARGET" && bash .agents/hooks/check-collaborative-git.sh)
git -C "$TARGET" status --short
```

審查完產生的 worktree diff 之後，再依專案自己的規則，另外決定是否、以及如何 commit 它。

### 由 agent 執行安裝時

這一節適用於空 repository。既有專案有預期中的 seeds，改走下一節的 `--managed-only`。
預覽和安裝是兩個分開的決定，agent 只能自行做第一個。

1. **檢查輸入。** `TARGET` 是帶有 `.git` 目錄的 repository 根目錄。`FRIDAY`
   是另一個目錄，裡面有 `install.sh` 與 `payload/`，而且是乾淨的 `main` checkout：
   `git -C "$FRIDAY" symbolic-ref --short HEAD` 印出 `main`，`git -C "$FRIDAY" status
   --porcelain` 什麼都不印。這個 checkout 自己的 `install.sh` 會啟動整個流程（它挑選 release，
   再交給該 release 的安裝程式），所以它應該是經審查的那一份。不是的話，停下來讓使用者選擇。
   在這項成立之前，不執行 `FRIDAY` 裡的任何東西，因為預覽會執行它的 `install.sh`。
   也要寫下使用者指定的 release，或他們要的是最新的。路徑和 release 都寫下來，才算完成。
2. **預覽。** 只以完整路徑執行 `bash "$FRIDAY/install.sh" --check "$TARGET"`（有指定 release
   時加上 `--release vX.Y.Z`），回報 `release:` 那一行和完整的 `NEW`／`IDENTICAL` 結果。只要出現
   任何 `CONFLICT` 或非零的結束碼，流程就在這裡停止。不要為了讓預覽通過而修改任何一個 repository。
3. **請求安裝。** 預覽不代表授權寫入，一開始交辦這件事的那則訊息也不算。只有在
   使用者以新的訊息點名這個 `TARGET` 和這個 release 之後，才能安裝。
4. **安裝並驗證。** 先再次確認 `FRIDAY` 是乾淨的、在 `main` 上，且預覽點名的是被授權的 release；
   任何一項變了，就停止。接著以同樣的旗標執行 `bash "$FRIDAY/install.sh" "$TARGET"`、第二次預覽、
   `FRIDAY_TREE=vX.Y.Z bash "$FRIDAY/bin/friday-lock" check "$TARGET"`（tag 取自 `release:` 那一行）、
   `(cd "$TARGET" && bash .agents/hooks/check-collaborative-git.sh)`
   與 `git -C "$TARGET" status --short`，每一項都照實回報。每一項都成功才算
   完成：安裝以 0 結束、第二次預覽每個檔案行都是 `IDENTICAL`、對照被授權的 release 的 lock check 回報
   `status: in sync`，且 self-check 通過。任何一步失敗，或安裝中途停止，就回報並停下。
   要怎麼復原目標，由使用者依它的 Git 歷史決定。

唯一會寫入的是 `install.sh`。agent 不會為了完成安裝而修改 Friday、它的
payload 或 lock。release 記錄在目標的 lock 裡，也記錄在目標專案自己的 adoption commit 裡，
依照該專案的慣例。

## 既有專案

已經有自己的 `AGENTS.md`、`.agents/AGENTS.md`、`.gitignore` 或 runtime 接線的專案，只取
managed core：

```sh
bash "$FRIDAY/install.sh" --managed-only --check "$TARGET"   # 預覽，不寫入任何東西
bash "$FRIDAY/install.sh" --managed-only "$TARGET"
```

`--managed-only` 複製 release 的 managed core、執行 `.agents/bin/setup.sh`，並寫入 lock。seeds 不論
內容為何都仍是你的，預覽會把每一個列出來，讓你看到還有哪些要以人工調和。全新安裝不會把任何 seed 記為
已提供（`seeds_offered: []`），所以下一次 [propagation](#持續保持最新) 會把缺少的每個 seed 提供一次；
不要的從該 branch 刪掉（內文標為必要的除外）。若已有 lock，則保留該 lock 已列出的 seed，所以你拒絕過的仍不會再被提供：

```
NEW .agents/docs/agent-rules.md
...
SEED AGENTS.md (yours; not touched)
SEED CLAUDE.md (missing; setup.sh creates it from Friday's seed)
SEED .agents/AGENTS.md (yours; not touched)
SEED .agents/protected-paths.conf (missing; not created)
SEED .gitignore (yours; not touched)
SEED .claude/settings.json (yours; not touched)
SEED .codex/hooks.json (identical to Friday's; not touched)
SEED .agents/hooks.json (missing; not created)
```

`SEED` 那一行也可能是 `(missing; not created)`；release 有附 `setup.sh` 時，兩個 root pointer
會是 `(missing; setup.sh creates it from Friday's seed)`；或是 `(identical to Friday's; not touched)`。

它可與預設的 release、`--release vX.Y.Z`、`--working-tree` 搭配。不加 `--managed-only` 時，同一個專案會被
拒絕，每個內容不同的 seed 都是一行 `CONFLICT`：這對空 repository 是正確的解讀，對既有專案則是用錯工具。
self-check 仍在最後執行，在帶有 guard 接線的 seeds（`.claude/settings.json`、`.codex/hooks.json`、`.agents/hooks.json`）
成為專案自己的、並接好線之前，它會失敗。

### 判讀預覽

`--check` 不寫入任何東西。真正執行時，它會寫入的部分仍維持寫入前拒絕的 preflight：任何 `CONFLICT` 都會
拒絕整個安裝，且不寫入任何東西。只看每一行 `SEED` 或 `CONFLICT` 後面的路徑。

| 該行 | 這是什麼 | 怎麼處理 |
| --- | --- | --- |
| `SEED AGENTS.md` | 你的 root pointer | **預期** —— 保留你的；它只需要指向 `.agents/AGENTS.md`（[指令見下](#指向行與-ignore-條目)） |
| `SEED CLAUDE.md` | 你給 Claude Code 的 root pointer | **預期** —— 保留你的；它只需要 import `.agents/AGENTS.md`。缺少時由 `setup.sh`（v1.1.0 起）從 seed 建立 |
| `SEED .agents/AGENTS.md` | 你的路由表 | **預期** —— 保留你的；把 Friday 的路由列加進去；缺少時要取得 seed，否則 self-check 會失敗 |
| `SEED .agents/protected-paths.conf` | 你的 protected-paths 清單 | **預期** —— 保留你的；缺少時在你加上之前什麼都不受保護（先放一份空的 seed 即可） |
| `SEED .gitignore` | 你的 | **預期** —— 把 Friday 的條目附加上去（[指令見下](#指向行與-ignore-條目)） |
| `SEED .gitleaks.toml` | 你的 gitleaks 設定 | **預期** —— 保留你的，並加上下方的 allowlist 區塊；managed 的 `secret-scan.yml` 會讀它，專案沒有時會失敗（先放一份 seed 的副本即可） |
| `SEED .claude/settings.json` | 你的 runtime 接線 | **預期** —— 加入 Friday 的三個 handler（[見下](#runtime-的-handler)），不要替換整個檔案；缺少時，在你加上之前安裝的 self-check 會失敗 |
| `SEED .codex/hooks.json` | 你的 Codex 接線 | **預期** —— 加入 Friday 的一個 handler，不要替換整個檔案；缺少它 self-check 會失敗 |
| `SEED .agents/hooks.json` | 你的 `agy` 接線 | **預期** —— 把 Friday 的 `friday-guards` 群組加進去，不要替換整個檔案；缺少時，在你加上之前安裝的 self-check 會失敗 |
| `SEED .agents/auto-merge` | 你的 auto-merge 開關 | **選用** —— 保留你的；缺少等於 `on`：在[條件](#auto-merge)成立時 agent 可以開啟 auto-merge。要關閉就寫 `off` |
| `SEED .github/rulesets/main.json` | 你的 branch ruleset | **選用** —— 需要 [server 端的 ruleset](#server-端的-ruleset) 時才取得 seed；self-check 不需要它 |
| `CONFLICT core.hooksPath` | 已經接上另一套 hook 管理工具（例如 husky） | **先決定** —— 接上 Friday 的 hook 會取代它，所以先用一個經過審查的變更把它的檢查移到 CI，再取消這項設定 |
| `CONFLICT .git/hooks` | `core.hooksPath` 生效後就不會再執行的 hook | **先決定** —— 把它們做的事移到 CI，或刻意捨棄 |
| `CONFLICT .claude/skills/<name>` | `setup.sh` 要建立的 Skill 連結被擋住，或兩個 Skill 同名 | **先決定** —— 改名或移除擋路的那一個 |
| **其他任何檔案的 `CONFLICT`** | **managed core** | **真衝突** —— 見下 |

`SEED` 列是 Friday 只負責 seed、之後就交給你的檔案（完整清單見 `bin/managed-core.txt` 中以 `!` 開頭的條目）。它發出的其他東西都是
managed core，最終必須 byte-identical。已經完全相同的 managed 檔案不是衝突，會顯示為 `IDENTICAL`。

專案自己在 commit 時做的檢查（測試、lint）目前在 managed hook 裡沒有位置，因為改過的 hook 會是 `drifted`：請移到 CI。

從你安裝的 release 取得 seed，或讀它來和自己的版本對照（`TAG` 是安裝輸出第一行的 tag）：

```sh
cd "$TARGET"
TAG=vX.Y.Z
seed() {
  [ ! -e "$1" ] || { echo "exists, not overwritten: $1" >&2; return 1; }
  mkdir -p "$(dirname "$1")" && git -C "$FRIDAY" show "${TAG:?set TAG first}:payload/$1" > "$1" ||
    { rm -f "$1"; return 1; }
}
seed .agents/AGENTS.md                                    # 寫出你沒有的 seed
git -C "$FRIDAY" show "${TAG:?set TAG first}:payload/.claude/settings.json"   # 印出內容，手動合併
```

#### 指向行與 ignore 條目

上面的區塊設定好 `TARGET` 與 `TAG` 之後，下面的指令把指向行加進你的 `AGENTS.md`，把 Friday 的條目加進你的
`.gitignore`。它只附加還沒有的內容，所以再執行一次不會有任何改變。請讀過 diff。
如果 `AGENTS.md` 是連結，就不會動它。如果你的 `.gitignore` 已經有 `docs/temp/*`，並用 `!` 開頭的行保留
其中的檔案，請刪掉新加的 `docs/temp/` 那一行：它會讓那個檔案也被忽略。

```sh
add_lines() {
  cd "${TARGET:?set TARGET first}" || return 1
  [ -L AGENTS.md ] || grep -qF '.agents/AGENTS.md' AGENTS.md ||
    printf '\n%s\n' 'Read `.agents/AGENTS.md` before working in this repository.' >> AGENTS.md
  lines=$(git -C "$FRIDAY" show "${TAG:?set TAG first}:payload/.gitignore") || return 1
  [ -z "$(tail -c 1 .gitignore 2>/dev/null)" ] || echo >> .gitignore
  printf '%s\n' "$lines" | while IFS= read -r line; do
    grep -qxF -e "$line" .gitignore 2>/dev/null || printf '%s\n' "$line" >> .gitignore
  done
}
add_lines
```

如果你保留自己的 `.gitleaks.toml`，請把下面這個區塊加進去，否則 managed scan 會在 Friday 自己的檔案上失敗，而且因為它讀取
整個歷史而一直是紅的。lock 在 `secret-scan` 這個名稱旁記錄了 sha256，會被當成 key；
`.agents/hooks/check-collaborative-git.sh` 為了測試放了刻意偽造的憑證：

```toml
[[allowlists]]
description = "Friday: the lock's sha256 lines, and a hook's deliberately fake test credentials"
paths = ['''^\.friday-lock\.json$''', '''(^|/)\.agents/hooks/check-collaborative-git\.sh$''']
```

如果你的 `.gitleaks.toml` 使用較舊的 `[allowlist]` 表，不要在它旁邊加上這個區塊，否則 gitleaks 會停止並顯示 "[allowlist] is deprecated, it cannot be used alongside [[allowlists]]"。請改把這兩個路徑加進你的 `[allowlist]` 的 `paths`。

managed 的 `secret-scan.yml` 會掃描整個 Git 歷史，所以一個舊的外洩或 fixture 憑證會讓它一直紅，直到被 allowlist。它只在推送到
`main`（以及 pull request）時執行，用 `ubuntu-latest`，所以在 private repository 會用掉 Actions 分鐘數。已經在跑 gitleaks 的專案會多一次掃描。

### runtime 的 handler

self-check 一次只回報第一個缺少的項目，所以執行前先把下面這些全部接好：

| 檔案 | matcher | Friday 的 handler |
| --- | --- | --- |
| `.claude/settings.json` | `Bash` | collaborative Git guard |
| `.claude/settings.json` | `Bash` | protected-paths guard |
| `.claude/settings.json` | `Write\|Edit\|MultiEdit\|NotebookEdit` | protected-paths guard，同一個 command |
| `.codex/hooks.json` | `^(Bash\|apply_patch)$` | collaborative Git guard，放在唯一使用這個 matcher 的條目 |
| `.agents/hooks.json` | `run_command`，位於 `friday-guards` 群組 | `agy` adapter |

它也需要 `.agents/AGENTS.md`。沒有的接線檔用 `seed` 取得。已經有的，用下面的指令把 Friday 的條目加進去。先 commit 你的檔案，只執行你有的檔案那幾行，每行一次，並讀過 diff。`jq` 讀不了的檔案（例如含有註解）會維持原樣，請手動合併。如果你的 `.codex/hooks.json` 已經有使用 Friday matcher 的條目，改把 Friday 的 handler 移進該條目的 `hooks` 陣列。

```sh
add_entries() {
  git -C "$FRIDAY" show "${TAG:?set TAG first}:payload/$1" > friday.new &&
    jq -s "$2" friday.new "$1" > merged.new &&
    { diff "$1" merged.new; mv merged.new "$1"; }
  rm -f friday.new merged.new
}
add_entries .claude/settings.json '.[1].hooks.PreToolUse += .[0].hooks.PreToolUse | .[1]'
add_entries .codex/hooks.json '.[1].hooks.PreToolUse += .[0].hooks.PreToolUse | .[1]'
add_entries .agents/hooks.json '.[1] + {"friday-guards": .[0]["friday-guards"]}'
```

### 真衝突

CONFLICT 出現在二十七個 managed-core 檔案之一，代表你的副本與 Friday 的已經分歧。
請逐檔對照你要採用的 release 調和，並放在一次經審查的 commit 裡：

```sh
git -C "$FRIDAY" show "vX.Y.Z:payload/<path>" | diff - "$TARGET/<path>"
# 採用 Friday 的版本。先 commit 你的版本：這會覆蓋它。
git -C "$FRIDAY" show "vX.Y.Z:payload/<path>" > "$TARGET/<path>"
```

除非你能精確說出你的版本為什麼不同，否則採用 Friday 的版本。如果你保留了差異，
那個檔案就不再是 managed core，整套機制也就再也無法告訴你任何關於它的事。hook 與 script 必須保持可執行（`chmod +x`）。
然後再執行一次安裝。

### 安裝替你做了什麼

從 `v1.1.0` 起，`.agents/bin/setup.sh` 是 managed core 的一部分，安裝會在目標中執行它（更早的 release
沒有它，由它的安裝程式自己接線）：它會設定
`core.hooksPath`、連結 runtime guard 與 Claude Code 的 Skills，並且只在 `AGENTS.md`
與 `CLAUDE.md` 不存在時才建立它們。它絕不覆寫不是它自己建立的東西，所以你自己的
pointer 會維持原樣。唯一會替換的，是指向 `../../.agents/skills/`（它自己寫入的
唯一形式）的斷掉的 `.claude/skills/<name>` 連結；其他任何斷鏈都會回報為 CONFLICT
並原封不動。要單獨預覽它：

```sh
cd "$TARGET"
bash .agents/bin/setup.sh --check   # 有東西會被改變時結束碼為 1
```

絕對不要複製整個 `.agents/` 目錄：那會覆蓋你剛剛合併好的路由表。

### 為什麼不讓安裝程式直接合併

因為對一個承載安全邊界的檔案做三方合併，可能產生一個**雙方都沒有審查過**的結果。
拒絕並把決定交還回去，是比較慢、比較無趣、但正確的行為 —— 見
`payload/.agents/docs/git-guideline/safety-boundary.md`。

## 安裝會檢查並拒絕什麼

`--check` 會回報 `NEW`、`IDENTICAL` 或 `CONFLICT`（搭配 `--managed-only` 時還有 `SEED`），遇到衝突時以
非零碼結束，且不會複製檔案、改變檔案權限、建立連結，也不會執行 self-check。兩種模式都會在對目標進行
任何寫入之前，先驗證所有先備條件、每一個目的地，以及目標現有的 hook 設定（任何設定範圍中生效、且不是
`.agents/githooks` 的 `core.hooksPath`，或接線後會被略過的 `.git/hooks` 裡的 hook 與 hook symlink）。
目標是 repository 的根目錄，而不是某個 `.agents/` 子目錄，且具有 `.git/` 目錄（linked worktree 會被
拒絕，因為安裝會寫入 `core.hooksPath`，它由同一個 repository 的所有 worktree 共用，而 linked worktree
的 branch 不一定帶有 `.agents/githooks`；請安裝到 main worktree）。它們也會檢查 `setup.sh` 將建立的 `.claude/skills/<name>` 連結，依複製完成後的 Skills
（目標自己的 `.agents/skills` 加上 payload 的）計算：兩個 Skill 同名、被真實檔案或目錄擋住、指向別處的連結、
複製後會變成有效的斷鏈、或不是 `setup.sh` 寫的斷鏈，都是衝突，所以安裝會被拒絕，而不是做到一半才停下。
任何非預期的目的地 symlink（包含祖先路徑上的 symlink）都視為衝突；只接受三種連結：那三個精確指定的
hook 連結（Claude 的 collaborative-Git 與 protected-paths 連結，以及 Codex 的那一個）、已經正確的 `.claude/skills/<name>` 連結，以及指向 `.agents/skills/`、會由
`setup.sh` 替換掉的斷鏈。

安裝會補齊缺少的檔案，並保留內容相同的既有檔案。當內容不同時，它會拒絕覆寫，`.claude/settings.json`
也包含在內。這裡刻意沒有提供強制（force）模式。請先在目標專案中審查並調和衝突，再重新預覽一次。與
payload 並存的專案特定檔案維持本地狀態；只有 payload 自己擁有的 hook 腳本，才會被賦予可執行權限。
Preview 比對的是內容與路徑型別，而不是可執行權限。Preflight 本身不是一個 transaction：之後發生的 I/O
或 self-check 失敗，可能會讓新檔案已經留在原地，而並行發生的目標端變更，也不在這個保證範圍之內。請在
重試之前先檢查結果；絕對不要對同一個目標同時執行多個安裝程序。Friday 複製的是它自己封閉的 payload 到
目標專案；它不會複製整個 Friday repository，也不會把目標專案連結（link）回 Friday。

## 採用之後

```sh
FRIDAY_TREE=vX.Y.Z bash "$FRIDAY/bin/friday-lock" check "$TARGET"   # 對照該 release：in sync
bash "$TARGET/.agents/hooks/check-collaborative-git.sh"
```

`bash "$FRIDAY/bin/friday-lock" check "$TARGET"` 拿消費端與它所在的 Friday checkout 比對，所以只有在
那個 checkout 的 payload 就是消費端採用的 release 時，它才會顯示 `in sync`。Friday 往前走之後它會顯示
`behind`，[持續保持最新](#持續保持最新)說明怎麼把消費端帶到下一個 release。

第一個 commit 會經過安裝剛接好的 hook。它們要求帶類型的 subject，而這麼大的變更還需要 body：

```sh
cd "$TARGET"
git add -- <你審查過的檔案>
git commit -m "chore: adopt Friday vX.Y.Z" \
  -m "Install Friday vX.Y.Z so that Git and the agent runtimes run its hooks and guards."
```

然後把[clone 之後的那一行](#每次-clone-之後)放進你專案的 README。

### Server 端的 ruleset

hook 只在本機，`gh` 或 REST API 可以繞過它。Server 端的那一層是 default branch 上的 GitHub
ruleset，完整安裝會給你它的檔案
`.github/rulesets/main.json`（用 `--managed-only` 安裝的話，用
`seed .github/rulesets/main.json` 取得）：不可刪除、不可 force push、變更要經過
pull request，並要 code owner 的一個 approving review。它是 seed，你可以修改；安裝不會套用它，
由 owner 用自己的 admin 登入，照
[enforcement reference](payload/.agents/docs/git-guideline/enforcement.md#the-server-side-ruleset)
裡的指令套用。套用前先照該節加上你的 required status checks 和 `.github/CODEOWNERS`。
只有在 agent 用自己沒有 admin 權限的帳號時，ruleset 才約束得到它；agent 若透過 admin
登入（例如 owner 自己的帳號）工作，ruleset 約束不到它。

免費方案的 private repository 不能使用 ruleset。那裡只有 hook，它們防的是手滑；不要宣稱更多。

### Auto-merge

pull request 的 review 結束後，agent 會開啟 auto-merge，但只限於 base branch 的規則能保證
owner 對最新 push 的 approval 決定 merge 的情況。payload 的 `.agents/bin/check-auto-merge`
負責檢查，guard 會在放行 `gh pr merge <n> --auto --squash -R <owner>/<repo>` 之前先執行它；
其他帶 `--auto` 的寫法一律擋下。要符合條件：套用上面的 ruleset、讓 `.github/CODEOWNERS`
只有一行 `* @your-login`、在 repository 設定中允許 auto-merge，並讓 agent 以自己有 write
權限的登入工作，且不設定 `GH_TOKEN` 或 `GITHUB_TOKEN`。讀不到規則的 repository（例如免費方案的
private repository）永遠不符合，merge 仍由人決定。repository 必須屬於 user 而非 organization，
因為 CODEOWNERS 那一行指的是 user。token 檢查看到的是 hook process 的環境；只在 shell profile
中 export 的 token 看不到，所以 profile 也不要設定這兩個變數。透過 `gh api` merge 或開啟 auto-merge
（`enablePullRequestAutoMerge`、`mergePullRequest`、`pulls/<n>/merge` 路徑）只擋下一般寫法，
不是每種寫法都擋（[仍會通過的寫法](payload/.agents/docs/git-guideline/enforcement.md#what-neither-layer-enforces)）；
真正擋得住那些寫法的是 server 端的 ruleset，它要求 owner 核准最後一次 push。請用上面的
標準寫法。要關閉就在 `.agents/auto-merge` 寫 `off`；安裝會建立這個 seed，內容為 `on`。檢查會從目標
repository 的 base branch 讀這個檔案，而不是本機 checkout，所以變更要 merge 之後才生效。可以自己檢查某個
pull request：

```sh
.agents/bin/check-auto-merge <n> -R <owner>/<repo>
```

## 持續保持最新

Friday 發了新 release 之後，會以 pull request 的形式送到每個 consumer，之後每台機器再各自更新自己的 clone。先找出符合你狀況的情境，再照它的步驟做。`$FRIDAY` 是你的 Friday checkout，也就是上面的 `~/.Friday`；`$CONSUMER` 是某個 consumer repository 的 clone。

| 情境 | 誰、在哪裡 | 前往 |
| --- | --- | --- |
| 想知道 repository 是否落後，或要取得某個 release | 任何人，在 consumer 的 clone 裡 | [在 consumer 裡](#在-consumer-裡先檢查再同步) |
| Friday 發了新的 release | 你，在執行 `friday-propagate` 的那台機器上 | [1](#1-friday-發了新的-release) |
| 某個 consumer merge 了 propagate 的 pull request | 每一台有那個 consumer clone 的機器 | [2](#2-propagate-的-pull-request-merge-之後) |
| 準備在某台機器上執行 `install.sh` 或 `friday-propagate` | 要執行的那台機器 | [3](#3-在機器上執行-friday-之前) |
| 不確定某個 consumer 目前在什麼狀態 | 任何一台機器 | [4](#4-consumer-目前在什麼狀態) |

### 在 consumer 裡：先檢查，再同步

沒有排程會通知 consumer 有新 release；想知道時自己問，在 consumer clone 的任何目錄執行：

```sh
.agents/bin/friday-check                  # 對最高的 release tag
.agents/bin/friday-check --to vX.Y.Z      # 對你指定的 release
.agents/bin/friday-check --diff           # 同時印出完整 diff
```

它印出這個 repository 所在的 release、比較的對象、目前狀態、同步會新增或修改的 managed 檔案與不再管理的檔案、
managed 檔案的本機修改、會提供的 seed，以及中間每個 release 的 changelog，最後給出取得該 release 的
`friday-sync` 指令，或說明不需要做任何事。它不改動 repository、Git ref 或 GitHub。它比較的是目前 checkout
的檔案，缺哪些 seed 則讀自你最後一次 fetch 的 `origin/main`，所以先 pull `main`。結束碼：`0` 已同步、
`1` 有差異、`2` 錯誤（錯誤絕不會回報成已同步）。

要取得該 release：

```sh
.agents/bin/friday-sync                   # 或 --to vX.Y.Z
```

它先印出同樣的報告，再對這個 repository 執行該 release 自己的 `friday-propagate`：需要在 `main` 且工作目錄乾淨，
用你的 `gh` 登入與 Git 身分開一個 sync pull request。它不發問，絕不 merge、開啟 auto-merge 或 force push；
`friday-propagate` 拒絕的（工作目錄不乾淨、managed 檔案被改過、branch 已存在）照樣拒絕並說明原因，
`--to` 指定比目前更舊的 release 也會拒絕。結束碼：`0` 完成或不需要做、`1` 拒絕，或 push、開 pull request 失敗（會印出原因）、`2` 錯誤。

兩者只需要 `git` 與 `jq`（同步另需 `gh`，以及帶有 `main` branch 的 `origin` remote），不需要本機有 Friday checkout：它們把 `.friday-lock.json` 指名的
repository（`friday.repo`，所以 fork 也適用）clone 到暫存目錄，結束時移除。測試時可用 `FRIDAY_URL` 指定其他
URL 或路徑。**它們會執行 Friday release tag 上的程式碼**，consumer 等於信任能在那裡 push tag 的人。
還沒有這兩個 script 的 consumer，要先由 Friday checkout 做一次同步（第 1 節）取得。

### 1. Friday 發了新的 release

1. 先把 checkout 更新到最新，做法見第 3 節。
2. 先預覽每個 consumer 會改什麼，再開 pull request：

   ```sh
   bash "$FRIDAY/bin/friday-propagate" --dry-run ~/path/to/consumer ...
   bash "$FRIDAY/bin/friday-propagate"           ~/path/to/consumer ...
   ```

   它會在每個落後的 consumer 開一個 pull request，帶上有變動的 managed-core 檔案。已經是最新的 consumer 不會被動到。它絕不覆寫 seed。consumer 缺少的 seed 只會提供一次，放在同一個 pull request（沒有其他變動時則開一個只含 seed 的 pull request）；
   不要的話從 branch 刪掉（內文標為必要的除外），之後不會再提供。pull request 內文會帶上 consumer 所跨 release 範圍內
   每個 release 的 `### Seed changes` 段落（[慣例](./CHANGELOG.md#seed-changes)，英文），沒有 seed 改動時
   用一行說明，若某個 release 改了 seed 卻沒有該段落則指名提醒；consumer 已有的 seed 若要修改，由你親手做。
3. 想在不改動任何東西的前提下，看每個 consumer 目前的狀況（release tag、讀自其 `origin/main` 的 lock 狀態、
   開著的 sync pull request，以及 `SEEDS TO OFFER`），執行
   `bash "$FRIDAY/bin/friday-propagate" --status ~/path/to/consumer ...`。全部 `in sync` 且沒有 seed 要提供時
   結束碼為 `0`；有任何一個不是，或有 consumer 有 seed 要提供（即使它的 lock 是 `in sync`）則為 `3`；
   工具錯誤或某列讀不到則為 `2`。`TAG` 是拿來比較的 release，不是 consumer 所在的版本；`LOCK` 表示 consumer 的
   `origin/main` 相對於它的狀態（較舊版本的 consumer 會是 `behind`）。consumer 所在的 release 是它 `.friday-lock.json` 裡的 `friday.tag`。
4. 由人 review 並 merge 每個 pull request，然後在每台機器上做第 2 節。

檢查：merge 之後，`bash "$FRIDAY/bin/friday-lock" check "$CONSUMER"` 會顯示 `in sync`。更多細節見[把變更帶到各個 consumer](./docs/updating-consumers.md#carrying-a-change-out-to-consumers)。

### 2. propagate 的 pull request merge 之後

在每一台有那個 consumer clone 的機器上：

1. 拉下最新的內容：

   ```sh
   git -C "$CONSUMER" switch main && git -C "$CONSUMER" pull --ff-only
   ```

2. 重跑接線。release 可能改了 hook 或 Skill 的連結：

   ```sh
   (cd "$CONSUMER" && bash .agents/bin/setup.sh)
   ```

   檢查：`(cd "$CONSUMER" && bash .agents/bin/setup.sh --check)` 回報沒有需要變更的地方。
3. 如果這個 pull request 改了 `.codex/hooks.json`，在你重新信任之前，Codex 會跳過這個專案的 hook：在 Codex 裡打開這個專案，執行 `/hooks` 並重新信任。如果只改了 hook 腳本本身，不需要重新信任。要確認 hook 有在執行，請 Codex 執行 `git branch -d friday-trust-probe`：guard 會回答 `BLOCKED:`。如果是 Git 回答沒有這個 branch，代表 hook 沒有在跑。
4. 在這個專案開一個新的 agent session，讓它載入新的檔案。

### 3. 在機器上執行 Friday 之前

`install.sh` 和 `friday-propagate` 用的一定是 release，不是這個 checkout 目前的內容，但它們要透過這個 checkout 才找得到 release。所以先 fetch：

```sh
git -C "$FRIDAY" fetch --tags origin && git -C "$FRIDAY" switch main && git -C "$FRIDAY" pull --ff-only
```

檢查：`git -C "$FRIDAY" describe --tags --abbrev=0` 印出的是 [Releases](https://github.com/ShenYo/Friday/releases) 上最新的版本。

### 4. consumer 目前在什麼狀態？

```sh
bash "$FRIDAY/bin/friday-lock" check "$CONSUMER"
```

要一次看多個 consumer，執行 `bash "$FRIDAY/bin/friday-propagate" --status <consumer>...`：唯讀的表格，列出 release tag、lock 狀態、開啟中的 sync pull request 與 `SEEDS TO OFFER`；有 consumer 有 seed 要提供時結束碼為 `3`。

`in sync` 表示已經是最新的。其他狀態，例如 `behind` 或 `tag-moved`，以及各自該怎麼處理，見[查看 consumer 目前的狀態](./docs/updating-consumers.md#knowing-where-a-consumer-stands)。

## 每次 clone 之後

隊友讀的是你的專案，不是這一頁，所以把這一行放進專案的 README：
"After you clone, run `bash .agents/bin/setup.sh`: Git does not clone the hook setting."

`core.hooksPath` 是 per-clone 設定，永遠不會被 clone 帶走。重新 clone 或 CI
checkout，在有人再次設定之前都**不會執行任何 commit 期的 hook**。clone 之後，以及專案的
Skills 變動之後，請執行：

```sh
bash .agents/bin/setup.sh   # --check 可預覽；在 linked worktree 中絕不寫入共用的 Git 設定
```

每個 clone 在 main worktree 執行一次即可。這項設定由 repository 的所有 worktree 共用，而相對路徑的
`core.hooksPath` 會對各自 worktree 的根目錄解析，所以 main worktree 接線之後，linked worktree
（`git worktree add`）已經會執行它自己 checkout 裡的 hook。在 linked worktree 中，只有要檢查這件事，
或其 branch 新增、移除或改名 Skill 之後才需要執行：它會連結該 worktree 的 `.claude/skills` 與其他屬於
該 worktree 的檔案，並且只讀取共用設定、不寫入。若這個 repository 從未接線，linked worktree 會回報
`CONFLICT core.hooksPath (unset; run bash .agents/bin/setup.sh in the main worktree <path>)`：
到該路徑執行即可。bare repository 沒有 main worktree，此時改為給出只需執行一次的指令：
`git -C <path> config core.hooksPath .agents/githooks`。

這無法用 hook 修復。checker 會把它回報成 note 而不是失敗，因為 CI checkout
永遠不會有它。

### setup.sh 做什麼

在 consumer 內的任何位置執行；clone 之後，以及新增、移除或改名 Skill 之後都要再執行。
`--check` 只預覽，不寫入任何東西。在 linked worktree 中，下面第一項只讀取共用的
`core.hooksPath`、絕不寫入；其餘各項與在 main worktree 時相同。

它做四件事：

- 把 `core.hooksPath` 設為 `.agents/githooks`（任何設定範圍中生效、且是別的值時，
  回報為 `CONFLICT`，不會覆蓋它），並回報缺少或不可執行的 Git hook，以及接線後會被
  略過的 `.git/hooks` 裡的 hook 與 hook symlink；
- 把 `.claude/hooks/guard-collaborative-git.sh` 與
  `.codex/hooks/guard-collaborative-git.sh` 連結到共用 guard，並把
  `.claude/hooks/guard-protected-paths.sh` 連結到 protected-paths guard（僅 Claude）；
- root 的 `AGENTS.md` 與 `CLAUDE.md` 不存在時，從 seed 建立；已存在時不論內容為何
  都不動它；
- 把 `.agents/skills` 底下的每個 Skill（深度 1 或 2、含 `SKILL.md` 的目錄）連結為
  `.claude/skills/<name>`，`<name>` 取自 Skill 的 `name:` frontmatter，沒有則用
  目錄名，讓 Claude Code 看得到它們。`.claude/skills` 裡已斷掉、或對不上任何
  Skill 的項目，會回報為 `STALE`，由人決定是否移除（以 `.` 開頭的名稱會被略過）。
  本身是 symlink 的 Skill 目錄不會被跟隨：解析後落在 `.agents/skills` 之外的，
  回報為 `SKIPPED`；落在其中的別名（如 `git-commit -> git/commit`）則靜默略過。

它絕不覆寫、移動或刪除不是它自己建立的東西。唯一的例外是指向
`../../.agents/skills/`（它自己寫入的唯一形式）的斷掉的 `.claude/skills/<name>`
連結，它會替換；其他任何斷鏈都是 `CONFLICT`。擋在路上的項目會回報為
`CONFLICT <path> (<reason>)` 並原封不動，其餘步驟照常執行，結束碼為 1；`--check`
在有東西會被改變時，結束碼同樣是 1。再執行一次不會改變任何東西，並會印出
`nothing to change`。安裝程式在目標中執行的就是這支腳本，而 `install.sh` 只會在 main worktree 這樣做。

## 在已完成 Bootstrap 的專案中啟動 Agent

> **摘要**：安裝會 seed root [`AGENTS.md`](./payload/AGENTS.md)、
> [`CLAUDE.md`](./payload/CLAUDE.md) 與 [`.agents/AGENTS.md`](./payload/.agents/AGENTS.md)；
> 不會生成 `GEMINI.md` 或 `setup-ai.sh`。clone 一個 consumer 之後、以及新增／移除／
> 改名 Skill 之後，執行 `bash .agents/bin/setup.sh`。先讀兩個 AGENTS，再選擇已安裝的
> 單一 runtime 啟動；各 runtime 的 trust 與原生行為仍須各自驗證。

在要求 agent 變更任何東西之前，請先從目標 repository 的根目錄，讀過那兩份
已安裝的 instruction 進入點：

```sh
cd '/absolute/path/to/new-project'
sed -n '1,240p' AGENTS.md
sed -n '1,240p' .agents/AGENTS.md
```

如果已經安裝了 Claude Code，就從該根目錄用 `claude` 啟動它。如果已經安裝了
Codex，就另外從該根目錄用 `codex` 啟動它；請依你實際要用的 runtime 來選擇，
而不是把兩者當成一套自動化的連續流程。在第一個 prompt 裡，請要求它先讀過
root 的 instructions，並回報它實際載入了哪些 instruction 文件，以及目前的
branch、HEAD 與 working-tree 狀態，再開始進行任何編輯。

Friday 會 seed 一個 import `.agents/AGENTS.md` 的 root `CLAUDE.md`，但不會生成
`GEMINI.md` 或 `setup-ai.sh`。Claude session 是否真的載入了那個 import，屬於
runtime 行為，本指南無法保證，所以請持續要求 agent 回報它實際載入了哪些
instruction 文件。原生的 workspace trust、callback 傳遞、優先序，以及其他 runtime 行為，仍屬於各
runtime 自己要補的證據工作。在 `agy` CLI `1.5.20`–`1.5.25`（於 scratch consumer clone 觀測）上，
從 repository 根目錄啟動 `agy` 會自動載入 `AGENTS.md` 與 `.agents/AGENTS.md` 並找得到
`.agents/skills/` 下的專案 Skills（遵守 `disable-model-invocation: true`；Skill 的
instructions 要在被呼叫時才會生效）；在 `1.5.25` 上也會透過 `.agents/hooks.json` 與
`.agents/hooks/agy-pretool-adapter.sh` 在 `run_command` 上執行兩支專案 guard
（只涵蓋 `run_command`，其他所有 `agy` 工具——包含任何會傳送輸入給執行中指令的工具——皆未涵蓋；
在 `1.5.25` 上，任何在印出合法 JSON 前發生的 hook 失敗，例如 `.agents/hooks.json` 遺失／無效、
launcher shell 失敗，或在負載下超過 `agy` 的 30 秒 hook 逾時，仍會 fail open）。Antigravity IDE
2.36.0 的即時 consumer 行為與 Gemini CLI 在這裡仍屬未驗證，所以本指南刻意不為
Gemini CLI 提供任何臆測性的啟動指令。

## 從 fork 發行 release

fork 本身就是 producer，而安裝程式執行的是它所安裝那個 release 自己的 `bin/friday-lock`。`v1.3.0`
（含）以前的 release，在它們自己的 `bin/friday-lock` 裡把 `ShenYo/Friday` 寫死，所以從其中任何一個
安裝的 consumer 會記載 upstream 為 producer。請依序進行：

1. clone 你的 fork，不是 upstream（`git clone <你的 fork 的 URL>`），讓 `origin` 就是 fork，所有指令
   都在這個 checkout 執行。安裝程式與 `friday-propagate` 都以 `origin` 檢查 release tag，安裝程式
   還需要本機有 `main`。
2. 在 branch 上設定 producer slug（見下），並透過 pull request merge 進 fork 的 `main`：release 是在
   `main` 上經審查的 commit 上建立的（`docs/releases.md`），而且 hook 接好線時，Friday 的 `pre-push`
   hook 會拒絕推送到預設 branch（`docs/safety.md`）。
3. 第一個 release 的版本號要高於 fork 已有的每個 release tag（upstream 最新的是 `v1.13.0`），讓版本順序
   沒有歧義。沒有 `--release`（`friday-propagate` 則是 `--tag`）時，安裝程式與 `friday-propagate` 會挑
   `origin` 上最高的 `vMAJOR.MINOR.PATCH` tag，用一次 `git ls-remote --tags origin` 讀取；只有你的
   checkout 才有的 tag（例如從 upstream remote fetch 來的）挑預設 release 時不列入考慮。如果那個 tag
   不在你的 checkout，工具會拒絕並要你 fetch tag，不會退而挑較低的。明確給 `--release` 或 `--tag` 時，
   任何有效的 release tag（新舊皆可）都接受。不論有沒有 `--tag`，`friday-propagate` 放進 pull request 的
   seed 說明只讀 `origin` 上同一個 tag 物件的 release tag：只有你的 checkout 才有的 tag 不讀；
   `origin` 上同名但是不同物件的 tag，`friday-propagate` 會拒絕執行，列出每個 tag，並給出用 `origin` 的版本取代它的指令
   `git fetch --force origin refs/tags/vX:refs/tags/vX`（一般的 `fetch --tags` 不會取代）（`bin/friday-seed-check` 不連網路，會讀所有本機的 release tag）。之後要帶入 upstream 的變更，和任何變更一樣經由 branch
   與 pull request。來自 upstream 的 seed 變更，必須在你自己的 changelog 條目裡寫成 Seed changes 段落，
   因為 `bin/friday-seed-check` 與 `friday-propagate` 讀的是 fork 的條目，依 fork 的 tag 名稱與最上面的條目
   查找。merge 帶進 `docs/changelog/v1.md` 的 release 標題若與 fork 自己的相撞（例如兩邊都有
   `## v1.4.0`），請改名或刪掉 upstream 那幾個相撞的標題，並把任何 seed 變更寫進 fork 自己的條目：
   兩個工具都依標題選條目，否則 fork 的 release 會帶到 upstream 的 Seed changes 段落。
4. release 的 pull request merge 之後，pull `main`，在 `main` 上含有 slug 修改的 commit（通常就是把
   changelog 條目改名的 release commit）上建立 annotated tag：
   `git tag -a vX.Y.Z <commit> --cleanup=verbatim -F <放 changelog 條目的檔案>`（tag 的訊息就是該條目，如
   `docs/releases.md` 所說），然後只推送 tag：`git push origin vX.Y.Z`。建立並推送 release tag 是人的步驟
   （`docs/releases.md`）。
   tag 必須是 annotated、在 `main` 上，且在 `origin` 上是同一個 tag object。fork 啟用 Actions 之後，
   merge release pull request 就會完成這一步（`docs/releases.md`）。fork 如果沒有任何 release tag，必要的 `tests`
   檢查可能會一直失敗，直到第一個 tag 推上 `origin`。
5. 從那個 checkout 安裝，例如先 `bash install.sh --check <target>`，再 `bash install.sh <target>`。

fork 的 consumer lock 必須記載 fork 自己的名稱。producer slug 只設定一次，就是
`bin/friday-lock` 開頭附近 `PRODUCER` 的預設值。記載其他 producer 的 lock
會被拒絕，訊息會同時寫出兩個名稱。

請在 fork 的第一個 consumer 安裝之前就改好預設值。lock 已經記載其他 producer
（包含 upstream）的 consumer，從那之後都會被拒絕。要把它轉過來，先對照它記載的
producer 檢查一次（`FRIDAY_PRODUCER=<那個 producer> bin/friday-lock check <consumer>`）。
結果是 `in sync` 或 `behind` 時，執行 `bin/friday-lock write <consumer>`；`behind`
只代表 fork 的 payload 已經往前走，下一次 propagation 會帶過去。結果是 `drifted`
時，先把 drift 的檔案處理好：write 會把檔案目前的內容當成新的基準，被蓋過去的
drift 之後不會再被回報。其他任何 status，先照該 status 自己的訊息處理，再檢查
一次才 write。`FRIDAY_PRODUCER` 只覆寫單一指令的預設值；不要在 shell profile 裡
export 它。

`payload/.agents/githooks/` 裡的 hook 訊息與 `payload/.agents/docs/agent-rules.md`
裡的連結，是刻意指向 upstream `ShenYo/Friday` 的。它們屬於 managed core 的
bytes：讓它們跟著 slug 走會改動每個 consumer 都帶著的檔案，因此需要發一次
release，而且每個 consumer 都要同步。`install.sh` 錯誤文字裡的 clone 指令也寫
upstream；它不會被複製到 consumer，所以 fork 可以自行修改。

## 採用不會給你什麼

在依賴以上任何東西之前，請讀
`payload/.agents/docs/git-guideline/enforcement.md`。它列出了哪些事沒有
任何東西在強制執行 —— `gh` 與 REST API 路徑、git plumbing、per-clone 的
`core.hooksPath` 等等。這些是防手滑的護欄，不是安全邊界。
