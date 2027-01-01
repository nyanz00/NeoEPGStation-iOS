# エンコード一覧と詳細

照合先は本体 34e4f61c の client/src 以下。サーバー側の変更は不要。

- pages/EncodePage.tsx と pages/EncodeDetailDialog.tsx に合わせ、通常時のカード選択で基本情報を開く。選択・並べ替え・変更処理中は開かない。録画詳細はアプリの既存画面へ遷移する。
- プリセットとログはタブを開いたときだけ取得する。進捗率は一覧と共有し、経過・残り時間は端末で毎秒更新する。状態変更や復帰時に詳細を再取得する。
- core/socket/SocketBridge.tsx と encodeNotifications.ts に合わせ、実行中の id と progressKey を watchEncode で購読する。既存の Engine.IO polling を使い、送信は pong と直列化する。updateStatus と引数なしの updateEncode は一覧を再取得し、進捗付きの updateEncode は該当行だけを更新する。
- ログ表示中は since を追加し、行 ID で置換・追加、firstLineId で古い行を削除し、直近 1000 行を保持する。差分に欠落があれば HTTP で補う。タブ離脱・ダイアログ終了でログ購読を解除する。ログは UIKit で可視行だけを描画し、全行コピーは保持データを使う。
- 検証は ios.yml の player-feedback / encode。tests/encode で通知形式とログ結合、NeoEncodeSmoke で iPhone・iPad の3タブ、購読切替、進捗とログ反映時の余分な再取得の有無を確認する。実サーバーでのネットワーク切断・再接続は模擬応答の試験範囲外。
