# Setsuna

Setsuna（旧 SumiPDF）は Windows、macOS、Android 用の PDF ビューアーです。どの版も MuPDF でページを描画します。Windows 版と macOS 版は文字選択・検索、4色の蛍光ペン・下線、電子署名にも対応しています。

## Android で読む

Android 8.0 以降の ARM64 または x86_64 端末には、GitHub Releases の `SetsunaAndroid.apk` をインストールします。APK は Setsuna 専用のリリース鍵で署名しています。[Android 版 v0.12.0](https://github.com/t11ii/Setsuna/releases/tag/v0.12.0)

- **Open PDF** からファイルを選ぶか、ファイル管理アプリで PDF を開くときに Setsuna を選びます。
- 上下にスワイプして連続スクロールし、二本指で拡大・縮小します。拡大すると指の間にあった箇所がそのまま画面に残ります。ページ番号をタップすると指定ページへ移動できます。
- 操作中は手元にある画像をすぐに表示し、停止後に画面に見える領域を鮮明に描き直します。ページ位置と表示範囲は Rust が計算します。[ビューアーの設計図（HTML）](docs/viewerArchitecture/rustViewerArchitecture.html)

## Mac で使う

1. Apple Silicon Mac では [Mac 版 v0.12.0](https://github.com/t11ii/Setsuna/releases/tag/v0.12.0) の `SetsunaMacArm64.zip` を展開し、`Setsuna.app` をアプリケーションフォルダに移して開きます。動作対象は macOS 15 以降です。バージョンはウィンドウ上部と **Setsuna → About Setsuna** に表示されます。
2. **⌘O** で PDF を開きます。Finder から「このアプリケーションで開く」で渡した PDF やドロップした PDF もタブで開きます。トラックパッドでページを縦にスクロールでき、ピンチで拡大・縮小できます。**⌘0** で幅に合わせ、**⌘J** で指定ページへ移ります。前回のタブとページを復元するかは **Setsuna → Restore Previous Tabs at Startup** で切り替えられます。
3. **⌘F** で検索し、**⌘G / ⇧⌘G** で一致箇所を移動します。本文をドラッグして **⌘C** でコピー、**⇧⌘H** で蛍光ペン、**⇧⌘U** で下線を引けます。色は **Tools → Annotation Color** で選び、**⇧⌘S** で注釈付きコピーを保存します。文字選択には PDF に収録されたテキストとフォント情報を使います。
4. **⌘S** で空の署名フィールドを選ぶか、ページ上をドラッグして署名枠を作ります。**Choose from Keychain…** で秘密鍵付きの署名用証明書を選択できます。`.pfx` または `.p12` ファイルを使う場合は **Open PFX / PKCS#12 file…** を選びます。ファイルはメモリー上で読み込みます。次回起動時には PFX のパスを呼び出せます。パスワードは入力の都度使います。
5. **Tools → Signature Appearance** で署名欄の左半分に置く PNG・JPEG や背景の透かし PNG を設定できます。署名済み PDF への追加署名は、既存の署名が許す位置で行います。新しいファイル名で保存すると、署名済みのページが別タブに開きます。

Mac の CLI は `Setsuna.app/Contents/MacOS/Setsuna` です。`--help` で書式を確認できます。`--inspect`、`--preview`、`--sign` のページ番号と座標の指定は Windows 版と共通です。PFX のパスワードを非対話で渡すときは、秘密を扱うツールの出力を `--pfx FILE --password-stdin` にパイプします。

## Windows で使う

1. Windows x64 用の ZIP を展開し、`Setsuna.exe` を起動します。対象は Windows 11 と Windows 10 バージョン 1709 以降の x64 環境です。旧版の設定フォルダがある場合は、その保存済みの証明書設定とタブ履歴を引き継ぎます。旧 SumiPDF の公開版も同じリポジトリから入手できます。[GitHub Releases](https://github.com/t11ii/Setsuna/releases)
2. PDF をウィンドウにドロップするか、**Open…**（Ctrl + O）で選びます。複数選ぶと、それぞれが同じウィンドウのタブに開きます。エクスプローラーの「プログラムから開く」や `Setsuna.exe "契約書.pdf" "別紙.pdf"` でも開けます。
3. ホイールまたはタッチパッドで縦にスクロールすると、ページの境目をまたいで読めます。タブをクリックして別の文書に移り、戻ると読んでいた位置・倍率・未保存の注釈が復元されます。各タブの × でその文書を閉じます。Ctrl + W は現在のタブを閉じます。
4. **Fit width**（Ctrl + 1）で各ページをウィンドウの幅に合わせます。縦長と横長のページが混在していても、ウィンドウを広げたり狭めたりしても、ページごとに倍率が変わります。**Fit page**（Ctrl + 0）で全体表示に戻ります。
5. ページ番号や検索結果から別の箇所へ移った後、**Alt + ←** で直前の位置と倍率に戻り、**Alt + →** で再び進めます。履歴はタブごとに最大100件です。ホイールでスクロールするたびに履歴が増えることはありません。

バージョンはウィンドウ左上のタイトルに表示されます。起動前は、エクスプローラーで `Setsuna.exe` を右クリックし、**プロパティ → 詳細 → 製品バージョン** で確認できます。

ウィンドウは濃いグレー、PDF のページは原本の色で表示します。メニューやツールチップは英語で表示します。ウィンドウ幅を狭めるとツールバーは1段のまま、鉛筆の **Edit** で蛍光ペン・下線・色・保存などの編集操作に切り替わります。チェックの **Done** で閲覧操作に戻ります。`?`（Shift + /）を押すとショートカット一覧が開き、Esc で閉じられます。ウィンドウのシステムメニュー（Alt + Space）の **Keyboard shortcuts…** からも開けます。左右の矢印の間にあるページ番号をクリックすると、指定したページに移動します。注釈や署名を付けるときは対象ページを単独で表示し、ツールを閉じると連続表示に戻ります。

### 前回のタブを開く

PDF を指定せずに Setsuna を起動すると、前回終了時のタブ、選択していたタブ、各 PDF のページ番号を復元します。見つからないファイルは読み飛ばします。初期設定はオンです。**Alt + Space → Restore previous tabs at startup** で切り替えられます。PDF を指定して起動した場合は指定したファイルが開きます。

### 文書内を検索する

**Ctrl + F** で検索欄を開き、語句を入力します。一致箇所がページ上で色付きになり、**Enter** または **F3** で次へ、**Shift + Enter** または **Shift + F3** で前へ移動できます。**Esc** で検索欄と色付けが消えます。検索は署名済みの PDF でも使えます。スキャン画像だけのページを検索するには OCR 済みの PDF が必要です。縦書きや文字情報を復元できないフォントは検索対象外です。検索は 256 MiB までの PDF に対応し、一度に最大 5,000 件を表示します。

検索欄を開いている間は、解析済みの文字と位置を最大 8 MiB までメモリに保持します。語句を打ち直すと、保持したページは入力直後に再検索します。検索欄を閉じるかタブを切り替えると、このメモリを解放します。

### 蛍光ペンと下線を使う

閲覧中に PDF 内の本文をドラッグすると、署名済みの文書でも選択した文字が青く表示されます。編集可能な PDF では **H** または **Highlight** で選択範囲に蛍光ペンを付け、**U** または **Underline** で下線を引けます。選択は1ページ内の複数行に対応し、**Esc** またはページ上のクリックで解除できます。

蛍光ペンや下線を繰り返し付けるときは、先にツールを選べます。

1. **Highlight**（蛍光ペン）または **Underline**（下線）を押します。消しゴムの右にある小さな正方形を押すと、黄・赤・緑・青から色を選べます。初期色は黄色です。選んだ色は蛍光ペンのアイコンの下にも表示され、これから付ける注釈に適用されます。
2. 文字の先頭から末尾までドラッグします。複数行を選ぶと、行ごとに色や下線が付きます。スキャン画像や余白では、蛍光ペンは塗りたい範囲の対角を、下線は線を引きたい位置で横にドラッグします。
3. **Eraser**（E）で、このタブで付けた蛍光ペンや下線をクリックして消せます。一度のドラッグで付けた複数行の注釈は一緒に消えます。元の PDF に含まれていた注釈はそのまま残ります。追加も削除も **Undo**（Ctrl + Z）で取り消し、**Redo**（Ctrl + Y または Ctrl + Shift + Z）でやり直せます。
4. **Save annotations…** でコピーを保存します。たとえば `契約書.pdf` の既定の保存名は `契約書-highlighted.pdf` です。保存後も、開いている文書で編集を続けられます。タイトルの `*` は未保存の変更を示します。

蛍光ペンは PDF 標準の Highlight 注釈、下線は Underline 注釈として保存します。文字位置を使う選択は横書きの一般的な欧文フォントや日本語の Identity-H フォントに対応します。縦書きフォントや特殊な文字配置では、画像と同じ操作で位置を指定できます。既に電子署名された PDF と暗号化 PDF は注釈の編集対象外です。

### 電子署名する

**毎回ドラッグで署名位置を指定する場合**は、ツールバー右端のペン先付きの **Sign**（Ctrl + S）を押し、署名を入れたい範囲をドラッグします。青枠と署名者を確認し、枠のそばの **Sign and save**（Ctrl + Enter）を押すと、原本と同じフォルダーに署名済みのコピーが保存されます。`申請書.pdf` なら `申請書-signed.pdf`、同名のファイルがあれば `申請書-signed-2.pdf` のように連番が付きます。原本と既存のコピーは上書きしません。

ドラッグした段階ではまだ署名されず、何度でも枠を描き直せます。保存先やファイル名を変えたい場合は、署名中にツールバーの **Sign and save…**（Ctrl + S）を使います。初回の証明書選択や、必要なパスワード・PIN の入力はどちらの保存方法でも同じです。

#### 署名欄・外観・証明書を選ぶ

1. **Sign** を押します。空の署名フィールドがあれば、ページ番号と名前が一覧に表示されます。印刷された署名欄やスキャンには **Draw signature box** を使います。空の署名フィールドがなく、新しい欄を作れる PDF では、最初からこのモードになります。不可視署名も選べます。
2. 署名画像を使う場合は **Signature appearance** を開き、**Choose signature image…** で署名欄の左半分に置く PNG または JPEG を選びます。画像は縦横比と PNG の透明部分を保って配置します。**Show certificate name on the left** で氏名表示に戻せます。署名画像と透かしの選択は次回の署名に引き継ぎます。

   背景には標準の紙模様を使えます。自分の透かしを使うときは、同じメニューの **Choose PNG…** で透過 PNG を、または **Choose Acrobat watermark PDF…** で1ページの PDF を選びます。
3. 鍵アイコンの **Choose from the Windows certificate store** を押します。「現在のユーザー」と「ローカル コンピューター」の両方の「個人」ストアから、秘密鍵付きで有効な署名用証明書を探します。同じ氏名の候補があるときは、**View details** で発行者や有効期限を確認できます。自分の証明書を選ぶと画面下部に署名者名が表示されます。

   **PFX ファイルをお持ちの場合**は、鍵アイコンの右隣にある **Load certificate from PFX** を押します。`.pfx` または `.p12` を開き、パスワードを入力してください。ファイルに署名用証明書が複数あれば、使用する証明書を選べます。証明書のファイルと署名者を記憶するので、次回は **Sign and save…** に進めます。パスワードの入力も省略するには、最初の入力時に **Remember password on this PC** にチェックを入れます。パスワードは Windows の DPAPI で現在のユーザー向けに暗号化します。ファイルを交換した場合は再度選択してください。

4. **Sign and save…** を押して新しいファイルに保存します。証明書をここで初めて選ぶこともできます。可視署名の右半分には証明書の氏名、**Date**、**Time** を別々の行で表示します。時刻は UTC です。画面で付けた注釈と署名の外観を含む PDF 全体が署名対象です。[参考にした Acrobat の署名表示](https://www.adobe.com/devnet-docs/acrobatetk/tools/DigSigDC/appearances.html)
5. 保存すると、署名済みのコピーが同じウィンドウの新しいタブで開きます。表示署名なら署名のあるページ、不可視署名なら保存前に表示していたページから確認できます。元の PDF には元のタブで戻れます。証明書や署名後の変更は、Acrobat Reader などの署名パネルで確認できます。信頼判定は受け手の証明書と検証環境によって決まります。

署名済みの PDF や注釈付きコピーを保存すると、ウィンドウ下部にファイル名と操作ボタンが一時的に表示されます。**Copy file** を押すと、保存した PDF ファイルをエクスプローラーやファイルの貼り付けに対応したアプリに Ctrl + V で貼り付けられます。**Open folder** は保存先でそのファイルを選択します。署名済みのコピーを表示した後は **Close original** で元のタブだけを閉じられます。

Windows ストアで選んだ証明書も、次回の署名時に呼び出せます。記憶した証明書と PFX の保存パスワードは、ウィンドウ左上のシステムメニュー（Alt + Space）の **Forget saved signing certificate** で消去できます。

初めて署名するときは、Acrobat DC 用に自分で設定した `%APPDATA%\Adobe\Acrobat\DC\Security\SignatureLogo.pdf` があれば、署名背景に使います。そのファイルがなければ Setsuna の紙模様が初期値です。Acrobat 内蔵の Adobe PDF ロゴは Adobe の許諾を要するため、公開版には含めていません。[Acrobat の透かし設定](https://www.adobe.com/devnet-docs/acrobatetk/tools/DigSigDC/appearances.html) · [Adobe のロゴ利用条件](https://www.adobe.com/legal/permissions/trademarks.html)

### 別の人が署名した PDF に自分の署名を追加する

受け取った署名済み PDF を開き、**Sign** で自分の署名欄を選びます。通常の承認署名で位置に制限がなければ、空いている場所をドラッグして新しい署名欄も作れます。鍵アイコンで自分の証明書を選び、**Sign and save…** を押すと、元ファイルの末尾に自分の署名を追記したコピーを保存します。先に署名した人の署名はその時点の版を、自分の署名は先の署名を含む新しい版を保護します。

文書の証明設定や既存署名による欄のロックがある場合、Setsuna では許可された既存の空欄を使います。変更が禁止された文書や対象欄がすべてロックされた文書には追加署名できません。先の署名者や証明書の信頼性は、必要に応じて署名前に Acrobat Reader などの署名パネルで確認してください。

### Claude Code・Codex から署名する

同じ Windows EXE をコマンドとして呼び出せます。`--inspect` で署名フィールドを列挙し、`--preview` でページや候補位置を PNG で確認し、`--sign` で署名済みコピーを作成します。印刷された欄やスキャンを扱うときは、エージェントがページ画像を読み、該当する矩形を指定します。使い方と PowerShell の実行例は ZIP にも同梱しています。[エージェント用ガイド](dist/signingGuide.md)

## 閲覧操作

| 操作 | キー・マウス |
| --- | --- |
| ファイルをタブで開く（複数選択可） | Ctrl + O、ドロップ |
| 次・前のタブ | Ctrl + Tab / Ctrl + Shift + Tab |
| 現在のタブを閉じる | Ctrl + W |
| ショートカット一覧を開く / 閉じる | ?（Shift + /） / Esc |
| ページの境目をまたいで上下に移動 | ホイール、タッチパッドの縦スクロール、余白からのドラッグ |
| 前後のページの先頭へ移動 | ← / →、Page Up / Page Down |
| 最初・最後のページ | Home / End |
| 指定ページに移動 | ページ番号をクリック、または Ctrl + G → 番号 → Enter |
| タブ内の閲覧履歴を戻る・進む | Alt + ← / Alt + → |
| 拡大・縮小 | Ctrl + ホイール、Ctrl + プラス / マイナス |
| ページ全体を表示 | Ctrl + 0 |
| ウィンドウの幅に合わせる | Ctrl + 1 |
| 拡大中の表示位置を移動 | ドラッグ、ホイール、Shift + ホイールで横移動 |
| 蛍光ペンを適用、またはツールの切り替え | H |
| 下線を適用、またはツールの切り替え | U |
| このタブで付けた注釈を消す | E → 注釈をクリック |
| 注釈の追加・削除を取り消す | Ctrl + Z |
| 取り消した操作をやり直す | Ctrl + Y または Ctrl + Shift + Z |
| 注釈付きコピーを保存 | Ctrl + Shift + S |
| 電子署名を開始、署名中は保存先を選んで署名 | Ctrl + S |
| ドラッグした枠のボタンが表示中に署名し、原本と同じフォルダーに保存 | Ctrl + Enter |

## 軽量化と署名の仕様

Windows 版の開発では、**操作への応答性を最優先**し、その次にメモリ使用量と配布サイズを抑えます。同じ環境と PDF で、起動から最初のページが見えるまで、スクロールの反応、署名枠を描いてからボタンを押せるまで、保存してから署名済みのページが開くまでを比較します。ファイルサイズを小さくするためにこれらの操作が遅くなる場合は、応答性を優先します。

- Windows 版では画面に見えているページの位置をスクロールと描画で共有します。等倍で描画できるときは、更新範囲にかかる行だけを描画に渡します。署名時に前回の透かしや署名画像を読み込む処理は、保存用のスレッドで行います。
- Windows の `tests/smoke.ps1` は署名欄のない 2 ページの PDF と記憶済みのテスト証明書を使い、署名枠を描けるまでの時間、ボタンが押せるまでの時間、署名済みタブが開くまでの時間、ワーキングセットと EXE サイズを記録します。時間にはテスト側で画面の状態を確認する間隔も含まれます。
- 閲覧・文字選択・検索には MuPDF 1.28.7 を使います。開いた PDF をストリームで読み、画面に入るページを優先して背景で描画します。ページを表示するサイズに直接描画し、MuPDF のアンチエイリアスで文字の輪郭を整えます。連続表示のページ画像キャッシュは100%以下で最大 48 MiB、拡大時は最大 144 MiB です。拡大時は閲覧位置のページに約3,355万画素まで割り当てます。タブを切り替えると、元のタブには閲覧位置・編集内容と最初に開いた PDF のハンドルを保持し、ページ画像を解放します。選択と検索は PDF に含まれる文字やフォントの対応表を使います。画像だけのページから文字を認識する OCR は搭載していません。[MuPDF](https://mupdf.com/)
- 本文を選択したり蛍光ペンや下線を使ったりするときに、描画とは別のスレッドでページの文字位置を求めます。閲覧中のテキスト選択では1ページ分の文字位置を保持します。新しい注釈は原文の末尾に追記します。
- 署名用の全文解析は署名操作時に行います。表示に使ったファイルストリームから原文を取り出し、PDF の末尾に署名フィールドと署名辞書を追記します。元ファイルは閲覧中、読み取り共有で開きます。大きな PDF に署名する際は、元データ・解析結果・出力に応じて追加のメモリーを使います。
- Windows の暗号プロバイダーが秘密鍵で SHA-256 の分離 CMS 署名を作成します。PDF の署名形式は `adbe.pkcs7.detached` です。署名日時には PC の時計を使います。認定タイムスタンプや長期検証情報の付与は未対応です。[Microsoft の署名 API](https://learn.microsoft.com/en-us/windows/win32/api/wincrypt/nf-wincrypt-cryptsignmessage)
- 非暗号化の PDF に初回署名と追加署名ができます。追加署名時は既存の署名のバイト範囲と署名制限を検査します。暗号化 PDF、XFA、相互参照の修復を要する文書、解釈できない署名制限、署名後のサイズが 4 GiB 以上になる文書は対象外です。

## ビルドと検証

### Android

JDK 21、Android SDK Platform 36、Build Tools 36.0.0、NDK r28c（28.2.13676358）、Rust stable、uv、GNU Make、zip を使います。`ANDROID_HOME` を SDK の場所に設定します。

```sh
rustup target add aarch64-linux-android x86_64-linux-android
cargo test --locked --offline --manifest-path android/core/Cargo.toml
bash scripts/packageAndroid.sh
```

通常の出力は `target/distribution/SetsunaAndroidUnsigned.apk` です。自分の鍵で署名する場合は `SETSUNA_ANDROID_KEYSTORE`、`SETSUNA_ANDROID_STORE_PASS_FILE` にファイルのパスを設定します。鍵の別名は `SETSUNA_ANDROID_KEY_ALIAS`（既定値 `setsuna`）、鍵のパスワードが異なる場合は `SETSUNA_ANDROID_KEY_PASS_FILE` で指定できます。署名と 16 KB アラインメントの検証後に `SetsunaAndroid.apk` が生成されます。対応するソース ZIP には MuPDF アーカイブも収録しています。

### macOS

macOS 15 以降、Command Line Tools（macOS 15 以降の SDK）、Rust stable、uv を使います。次のコマンドで MuPDF 1.28.7 の公式ソースの SHA-256 を検証し、現在の Mac のアーキテクチャ向けにビルドします。

```sh
bash scripts/packageMac.sh
open target/distribution/Setsuna.app
```

同じディレクトリにアプリ ZIP と対応するソース一式 `SetsunaSource.zip` が作成されます。ローカルビルドは ad-hoc コード署名です。ソース ZIP を展開してビルドする場合は `CARGO_NET_OFFLINE=true bash scripts/packageMac.sh` を使えます。ダウンロード済みの MuPDF ソースアーカイブを使うには `SUMIPDF_MUPDF_SOURCE_ARCHIVE` にそのパスを指定します。

```sh
export SUMIPDF_MUPDF_DIR="$(bash scripts/prepareMacMupdf.sh)"
export MACOSX_DEPLOYMENT_TARGET=15.0
cargo test --locked -- --include-ignored
bash tests/macos/testIdentity.sh
bash tests/macos/testWindow.sh
bash tests/macos/smoke.sh target/distribution/Setsuna.app
```

外部署名検証には OpenSSL、NSS、Poppler を使用します。証明書のテストは一時フォルダに作成した鍵を使います。ウィンドウテストはログイン中の Mac で実際に PDF を開き、描画・ページ移動・検索とタブの開閉を確認します。

### Windows

Windows x64 の Rust stable、PowerShell 7、Visual Studio 2022 Build Tools の C++ デスクトップ開発ワークロードでビルドできます。

```powershell
$env:CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUSTFLAGS = "-C target-feature=+crt-static"
./scripts/prepareMupdf.ps1
cargo test --locked --target x86_64-pc-windows-msvc
cargo build --release --locked --target x86_64-pc-windows-msvc
./tests/smoke.ps1 -Executable ./target/x86_64-pc-windows-msvc/release/Setsuna.exe
```

Windows 用のテストは一時証明書を使う署名、改ざん検出、実際の PDF のレンダリングを扱います。PowerShell 7 のスモークテストは、複数の PDF を開き、タブ切り替え、未保存の注釈の復元、署名位置の選択を検査します。240 ページのテスト文書では、ページをまたぐスクロールや連続操作後の表示位置を調べ、操作時間とワーキングセットを記録します。CLI テストは現在のユーザーの個人ストアに一時証明書を作り、管理者権限のある Windows CI ではローカル コンピューターの個人ストアに追加署名用の一時証明書も作ります。PNG を指定した署名と原本のハッシュを検査した後、証明書とテスト鍵を削除します。同じ検査を実行する [Windows CI](.github/workflows/windows.yml) も付属しています。

Windows CI の手動実行で `compare_startup` を選ぶと、同じ Windows ランナーで今回ビルドした EXE と v0.9.8 を、保存済みタブのない状態から交互に起動します。ウィンドウが見えるまでと、PDF の最初のページが見えるまでを計測し、中央値と95パーセンタイルを記録します。

OpenSSL、NSS の certutil・pk12util、Poppler の pdfsig、pdftotext、pdftoppm が使える環境では、以下で外部検証テストも実行できます。保存した PDF を画像に描画し、蛍光ペンと下線の4色、複数行の選択範囲、回転・トリミング後の位置を確認します。追加署名では別々のテスト証明書を使い、2 件の署名の有効性、署名後に変更された版の検出、両方の署名欄の描画を検査します。

```sh
cargo test --locked -- --include-ignored
```

## ライセンスと対応するソース

Setsuna は GNU Affero General Public License version 3（AGPL-3.0-only）で配布します。ライセンス本文と依存コンポーネントの表示は、Windows ZIP、Mac アプリの `Contents/Resources`、Android APK の `assets` に同梱します。[LICENSE](LICENSE) · [第三者ライセンス](THIRD-PARTY-NOTICES.md)

`SetsunaSource.zip` にはアプリ本体、MuPDF 1.28.7 のソース、固定された Rust 依存関係、3 つの OS 向けのビルド手順を収録します。Windows 上では `./scripts/prepareMupdf.ps1` の後に `cargo build --release --locked --offline --target x86_64-pc-windows-msvc` を実行します。macOS から MinGW-w64 で Windows x64 版を作る手順も同梱しています。[Windows クロスビルド](scripts/crossWindows.sh)
