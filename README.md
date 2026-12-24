# Claude 利用制限モニター

Claude の 5 時間制限と週間制限の使用率を、Windows のタスクバーに常時表示するアプリです。

- タスクバー(通知領域の左)に `5h 37%` / `7日間 2%` を表示。クリックで詳細、左右ドラッグで位置調整、右クリックでメニュー
- 詳細画面で残り時間・リセット時刻を確認。週間枠の配分メモも残せます(自動保存)
- 50% 以上で黄色、80% 以上で赤に変わります
- 通信できないあいだは前回の値を表示し、円の中央の点が灰色になります

## ログインについて

このアプリ自体にログイン画面はありません。PC にインストール済みの [Claude Code](https://code.claude.com/docs/ja/setup) に使用量を問い合わせるので、**Claude Code に一度ログインしてあれば、そのまま使えます**。

- アクセストークンの期限が切れても、Claude Code が自動で更新します
- 認証情報をこのアプリが読み取ったり保存したりすることはありません
- 問い合わせではモデルを呼び出さないため、利用枠は消費しません
- Claude Code のログイン自体が失効したときだけ、画面に「Claude にログイン」ボタンが出ます

## 使い方

必要なもの: Windows 10 (1903 以降) / 11、Pro・Max などのサブスクリプションでログインした Claude Code

1. GitHub の **Actions → build → 最新の実行 → Artifacts** から `ClaudeUsageMonitor` をダウンロードして展開
2. `ClaudeUsageMonitor.exe` を好きな場所に置いて起動
3. 歯車ボタン →「Windows の起動時に自動で開始する」にチェック

署名のない exe なので、初回に SmartScreen の警告が出ることがあります。

自分でビルドする場合は [.NET SDK](https://dotnet.microsoft.com/download) 8 以降を入れて:

```
dotnet build src -c Release -o dist
```

## 制限事項

- 使用量の取得には Claude Code の `get_usage` 要求を使っています。Anthropic が**実験的**としている機能で、Claude Code の更新により使えなくなる可能性があります
- Windows 11 にはタスクバーへ部品を埋め込む公式の方法がないため、タスクバーの上に重ねて表示しています。アプリのボタンが多いと重なることがあるので、ドラッグで位置をずらしてください
- 表示はメインモニターのタスクバーだけです。縦置きのタスクバーでは通知領域のアイコンのみになります
- WSL の中にだけ入っている Claude Code には対応していません

設定とメモは `%LOCALAPPDATA%\ClaudeUsageMonitor\settings.json` に保存されます。
