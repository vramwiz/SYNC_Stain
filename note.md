# SYNC_Stain 作業ノート

- 表示名は「汚れ演出」、グループは「SYNC」。本番は SYNC_Stain.dproj / SYNC_Stain.auf2。
- SYNC_WeatherFX のビルド構成を継承し、SYNC_Twinkle の編集フォームと自由線データを使用する。操作は README.md を参照する。
- Setup は SYNC_WeatherFX からファイル内容をそのままコピーした。配布スクリプトとカタログの対象は WeatherFX。

## ビルド

- Delphi 37.0 / Win64。IDE では `SYNC_Stain.dproj` を直接開く。
- プロジェクトルートで `rsvars.bat` を呼び、MSBuild で Debug / Release の両方を実行する。警告0・エラー0と AUF2 の更新を確認し、最後に Release を配置する。

```powershell
cmd /c 'call "C:\Program Files (x86)\Embarcadero\Studio\37.0\bin\rsvars.bat" && msbuild SYNC_Stain.dproj /t:Build /p:Config=Debug /p:Platform=Win64'
cmd /c 'call "C:\Program Files (x86)\Embarcadero\Studio\37.0\bin\rsvars.bat" && msbuild SYNC_Stain.dproj /t:Build /p:Config=Release /p:Platform=Win64'
```

全体を再ビルドし、ログを残す場合:

```powershell
New-Item -ItemType Directory -Path Win64\BuildLogs -Force | Out-Null
cmd /c 'call "C:\Program Files (x86)\Embarcadero\Studio\37.0\bin\rsvars.bat" && msbuild SYNC_Stain.dproj /t:Rebuild /p:Config=Debug /p:Platform=Win64 /fl /flp:"logfile=Win64\BuildLogs\Debug.log;verbosity=normal;encoding=UTF-8"'
cmd /c 'call "C:\Program Files (x86)\Embarcadero\Studio\37.0\bin\rsvars.bat" && msbuild SYNC_Stain.dproj /t:Rebuild /p:Config=Release /p:Platform=Win64 /fl /flp:"logfile=Win64\BuildLogs\Release.log;verbosity=normal;encoding=UTF-8"'
```

## ビルド後イベントとプロジェクト登録

- 出力先は Debug / Release 共通で `C:\ProgramData\aviutl2\Plugin\SYNC_Stain\`。DLL を `SYNC_Stain.auf2` へコピーし、成功後に DLL を削除する。Release では RSM も削除する。
- イベントはコピー元の一行の `copy ... && del ...` を維持する。後続コマンドが `if` の条件内へ取り込まれる `&&if errorlevel ...` の連結へ戻さない。
- DCU は `Win64\Debug\DCU` / `Win64\Release\DCU`。AUF2 の更新時刻・サイズと、DLL / Release RSM が残っていないことを確認する。
- デバッガーホストはコピー元 `.dproj` と同じ `D:\aviutl2_v2.1.16\aviutl2.exe` を両構成で使用する。
- ユニット追加時は `.dpr` の `in` と `.dproj` の `DCCReference` を両方更新する。現在の検索パスは `Source\Common`、`Source\Lib`、`Source\Lib\FilterTable`、`Source\Plugin\Filter`。
- 開いている `.dpr` / `.dproj` を外部更新した場合は、IDE で開き直して参照を読み込む。古い内容で保存して追加ユニットの参照を失わないようにする。
- MSBuild 成功と IDE の Code Insight・メッセージ表示は区別する。IDE 内のビルドを未確認なら、確認済みと報告しない。

## コメント・分割・文字コード

- ユニット先頭に目的と責務を書く。
- 公開処理には入力、出力、重要な副作用を記載する。必要に応じて値の単位、状態の有効範囲、所有権、保存対象も明記する。
- ホストの画像・テーブル・項目ポインター、描画バッファ、キャッシュは、誰が保持・解放するかを書く。コードをそのまま言い換えるコメントは避ける。
- 日本語を含む `.pas` / `.dpr` / Windows PowerShell 用 `.ps1` は UTF-8 BOM 付きとし、改行は CRLF にする。
- 1ユニットは約1,500行を目安に責務で分割する。UI・描画・データ処理を分け、フォームの `.pas` と `.dfm` は同じフォルダーへ置く。
- SDK 型の順序・サイズ・配置を変更する場合は公式定義と照合する。ホスト所有ポインターをコールバックの外へ保存せず、DLL 境界へ例外を漏らさない。

## 検査とアプリ操作

- 通常のビルド・検査では AviUtl2 と IDE を起動・操作しない。画面操作はユーザーから明示依頼がある場合に行う。
- 本体を検査する場合は同じ本番 AUF2 を読み込む。検査用の別プラグインは追加しない。
- コピー元プロジェクト、ユーザーの AUP2、他のプラグインは変更しない。

## ソース配置と状態

- `Source/Plugin/Filter` はホスト登録、項目、自由線エディターを担当する。自由線はエフェクトの非表示項目へ画像内の正規化座標を保存する。閉じると保存し、上限は1,024本、合計65,536点。Undo・Redo の履歴は40操作。
- `Stain_Surface.pas` は自由線の距離場と全体の質感を最大辺896画素の格子へ生成する。`Stain_Cleaning.pas` は汚れの範囲、拭き方、幅と道具の寸法から動きを生成する。同一の姿勢を道具と接触圧に使い、経過時間からそのフレームまでの拭き跡を求める。
- `Stain_Renderer.pas` は汚れ、拭き跡、完了演出を時間で切り替える。`Stain_Framebuffer.pas` は D3D11 合成を担当する。合成は入力のアルファを保ち、道具だけを通常のアルファ合成で重ねる。オブジェクトでは映像コールバックの RGBA8 入出力も使用できる。
- 描画格子、道具の経路、累積接触圧、プレビューはエフェクトごとに保持し、描画サイズや設定に応じて更新する。時刻による描画結果はシークやフレームの評価順に依存しない。

## 検査結果

- Delphi 37.0 で Win64 Debug と Release を再ビルドし、両方とも警告0・エラー0。設定とビルドイベントは WeatherFX から継承し、プロジェクト名、GUID、ソース参照、出力先を SYNC_Stain 用に設定した。Setup の5ファイルはコピー元と SHA-256 が一致した。
- 両構成の本番 AUF2 で、汚れ8種、局所と全体の組み合わせ、透明領域、シード、5種類の拭き方、シークの再現性、清掃完了時の汚れ解除、完了演出、専用UIからの自由線保存を確認した。比較用の描画25枚は Debug と Release で一致した。
- D3D11 WARP でオブジェクト画像と単体フィルターの合成を検査した。検査用ホストでの Release の参考値は、1080p の連続拭き掃除で 16.1 ms/フレーム（画像転送・読み戻しを含む）。
- Release の配置先は C:\ProgramData\aviutl2\Plugin\SYNC_Stain\SYNC_Stain.auf2。4,153,856 バイト、SHA-256 は 86374445586732B4D9DAC2BB156F37A192774F640C469F48662C5CC3E2276F6D。配置先に DLL・RSM は残っていない。
- ビルドログは Win64/BuildLogs。検査ログと描画見本は Win64/Verification。AviUtl2 本体での画面操作、AUP2 への保存・再読込は未検証。

## 2026-12-08 斜め拭き（右下）の追加

- 「拭き方の種類」の末尾に右下を中心とする楕円弧の拭き方を追加した。道具は弧を交互に折り返して右下へ近づき、先に中心へ着いたときは清掃終了時までそこで待つ。局所汚れだけが有効なときは、その範囲の右下を中心にする。
- Win64 Debug・Release は警告0・エラー0。検査用ホストで複数回の折り返し、右下への収束、局所範囲とシークを確認した。描画116枚が両構成で一致し、既存の25枚も変更前と一致した。
- 当時の動作見本は `Win64/Verification/Previous_Stain_Diagonal_BottomRight.gif`。更新した Release AUF2 の SHA-256 は 332AC11E0217D326A191B5E81807EBCF07F0653FB51B44C0CCCE8F33F28B1D4E。

## 2026-12-08 斜め拭き（左上）の調整

- 選択肢を開始位置に合わせて「斜め拭き（左上）」に改名した。折り返しの前後で位置と半径を引き継ぎ、次の折り返しまでの移動区間で半径を連続的に縮める。
- 検査用ホストで区間内の半径減少とシーク再現性を検証した。修正前の本番 AUF2 は区間内の半径減少の検証に失敗し、修正後の両構成で成功した。描画116枚が両構成で一致し、既存の25枚も変更前と一致した。
- Win64 Debug・Release は警告0・エラー0。配置した Release AUF2 の SHA-256 は 057EADE1D3E8F2682022B83BDC321318B9C5CA96620A407443686BB563CE9921。動作見本は `Sample/Stain_Diagonal_TopLeft.gif`。

## 2026-12-08 拭き方のバリエーション

- 軌跡拭きと直線拭きに0〜1の切り替え、斜め拭きに0〜3の開始位置を追加した。数値は拭き方ごとに保存し、選択中の拭き方に対応する項目だけを表示する。円形拭きは直接選択する。
- 旧 AUP2 が選択肢名を保存するため、旧「拭き方の種類」を非表示項目として引き継いだ。初期選択の「旧設定を引き継ぐ」は、旧項目の値を使う。新規配置では旧項目が初期値の「演出なし」となり、汚れを維持する。
- Win64 Debug・Release は警告0・エラー0。検査用ホストで項目の表示条件、新旧設定の描画一致、斜め拭きの4つの開始位置とシークを確認した。描画124枚が両構成で一致し、変更前の116枚も一致した。AviUtl2 本体での表示と AUP2 再読込は未検証。
- 4つの開始位置の比較は `Sample/Stain_Diagonal_Starts.png`。配置した Release AUF2 の SHA-256 は 7D9CF06689A630D1063BA020C14ADDE747707B1819661F1714D973F7B7385E1C。

## 2026-12-08 円形拭きの回転方向

- 円形拭きに回転方向を追加した。0は時計回り、1は反時計回り。旧設定の円形拭きは時計回りを使う。両方向とも同じ位置から内側に進み、中心に達した場合は清掃終了時までそこで待つ。
- 両構成の検査用ホストで、回転方向、旧設定、中心での停止、シークの再現性と設定項目の表示条件を確認した。既存の描画124枚は変更前および Debug・Release で一致した。
- Win64 Debug・Release は警告0・エラー0。配置した Release AUF2 の SHA-256 は A0664FB20482A575AF91394AE0AE5948AB4C365594F01E021E9D1E47A40F6F0B。
