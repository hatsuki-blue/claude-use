# Claude 利用制限モニター

Claude の 5 時間制限と週間制限の使用率を、Windows のタスクバーに常時表示する非公式アプリです。

**[ClaudeUsageMonitor.exe をダウンロード](https://github.com/hatsuki-blue/claude-use/raw/main/download/ClaudeUsageMonitor.exe)** ([使い方](#使い方))

- タスクバー(通知領域の左)に `5h 37%` / `7日間 2%` を表示。円は 7 日間、下の線は 5 時間の使用率です。クリックで詳細、左右ドラッグで位置調整、右クリックでメニュー(位置を戻すのもここから)
- 詳細画面で残り時間・リセット時刻を確認。週間枠の配分メモも残せます(自動保存)
- 50% 以上で黄色、80% 以上で赤に変わります
- 円の中央の点は、ふだんはオレンジです。予定より 15 分以上新しい値を取れていないときや、ログインなどの操作が必要なときは灰色になります(前回の値を表示し続けます)

## ログインについて

このアプリ自体にログイン画面はありません。PC にインストール済みの [Claude Code](https://code.claude.com/docs/ja/setup) に使用量を問い合わせるので、**Claude Code に一度ログインしてあれば、そのまま使えます**。

- アクセストークンの期限が切れても、Claude Code が自動で更新します
- 認証情報をこのアプリが読み取ったり保存したりすることはありません
- 問い合わせではモデルを呼び出さないため、利用枠は消費しません
- Claude Code のログイン自体が失効したときだけ、画面に「Claude にログイン」ボタンが出ます

## 使い方

必要なもの: Windows 10 (1903 以降) / 11、Pro・Max などのサブスクリプションでログインした Claude Code

1. [ClaudeUsageMonitor.exe](https://github.com/hatsuki-blue/claude-use/raw/main/download/ClaudeUsageMonitor.exe) をダウンロード(GitHub へのログインは不要)
2. 好きな場所に置いて起動
3. 必要に応じて、タスクバーの表示をクリック → 歯車ボタンから設定
   - **Windows の起動時に自動で開始する**(初期設定はオフ)
   - **自動更新の間隔**: 1〜30 分(初期設定は 5 分)

新しい版に入れ替えるときは、右クリック →「終了」で古い版を閉じてから、exe を置き換えて起動してください。設定とメモは引き継がれます。

署名のない exe なので、ダウンロード時や初回の起動時に警告が出ることがあります。

自分でビルドする場合は [.NET SDK](https://dotnet.microsoft.com/download) 8 以降を入れて:

```
dotnet build src -c Release -o dist
```

配布しているのは `download/ClaudeUsageMonitor.exe` です。新しい版を出すときは、`src/ClaudeUsageMonitor.csproj` の `Version` を上げてビルドし、できた exe に差し替えます。

## 制限事項

- 使用量の取得には Claude Code の `get_usage` 要求を使っています。Anthropic が**実験的**としている機能で、Claude Code の更新により使えなくなる可能性があります
- 使用量の問い合わせは、多すぎるとサーバーに断られます。基準は公開されていませんが、同じアカウントの Claude Code の分も数えられるようです。断られたときは 5 分以上待って取り直し、しばらくのあいだ、選んだ間隔より控えめに更新します
- Windows 11 にはタスクバーへ部品を埋め込む公式の方法がないため、タスクバーの上に重ねて表示しています。アプリのボタンが多いと重なることがあるので、ドラッグで位置をずらしてください
- 表示はメインモニターのタスクバーだけです。縦置きのタスクバーでは通知領域のアイコンのみになります
- WSL の中にだけ入っている Claude Code には対応していません

設定とメモは `%LOCALAPPDATA%\ClaudeUsageMonitor\settings.json` に保存されます。
