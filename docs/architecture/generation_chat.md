# 対話型画像生成の設計と実装順序

設計確認日 2026-11-19。対象はWindowsのローカル生成ワーカーとFlutterの生成・閲覧画面。

1. ローカルワーカーに会話、条件別の参照、生成案を保存する。Ollamaの構造化出力を検証し、既存のプリセットと永続ジョブを使う。生成案の承認と送信の再試行を同じジョブに結び付ける。
2. Flutterに会話履歴、PDFページと画像ファイルの参照選択、生成案の編集、生成結果を追加する。既存の手動生成と個別の画像解析は引き続き利用できる。
3. 作者タグとLoRAの対応をモデル系列ごとに管理する。ControlNet・IP-Adapterを使用する場合は、インストール済みノードと互換性のあるAPIワークフローをプリセットに登録する。利用可能な構成を確認画面に表示し、適用できない参照はVLMの記述を使用する。
4. 構造化出力の拒否、部分修正、参照の独立性、プリセットの互換性、送信再試行をテストし、既存の解析・生成ジョブとWindows Releaseを検証する。

Character・Style・Pose・Scene・Constraintsは独立した条件。各回の生成案は参照画像IDと条件のスナップショットを保持し、変更のない条件は前回から引き継ぐ。参照の役割は画面で指定し、AIが特定できない作者・人物などは会話で確認する。文書名、作者タグ、画像の記述はモデルへの入力データとして扱う。

生成案を組み立てるモデルはOllamaのローカルモデル。画像の記述は既存の `ImagePromptService` とGPU調整を使用する。生成キュー、結果の取り込み、手動生成は `GenerationJobs` と `GenerationPresets` を共用する。LLMが選べる値は現在のプリセットと明示した参照に絞り、APIグラフは管理者が登録したローカルワークフローからサーバーが構築する。

会話と参照画像はローカル生成ライブラリのSQLiteに保存する。自動転送は従来どおり完成画像を対象とし、会話や参照元のPDFページはローカルPCで扱う。

APIの根拠は [Ollamaの構造化出力](https://docs.ollama.com/capabilities/structured-outputs) と [ComfyUIのサーバールート](https://docs.comfy.org/development/comfyui-server/comms_routes)。

## 使い方とローカル設定

- Windowsの「生成画像」から「画像を生成」を開く。PDF閲覧画面の「この画像を参考に生成」からは表示中のページを追加できる。別の資料を使う場合は、その資料を開いて同じ会話を選び、参照の役割を指定する。
- 生成案の詳細を展開するとプロンプトや設定を編集できる。「この内容で生成する」で既存のジョブキューに送信する。手動フォームは右上の「手動で画像生成」からも開ける。
- 右上の「作者タグとLoRA」で作者タグ、モデル系列、LoRA、トリガーワード、モデル強度・CLIP強度を登録する。PDFに複数の作者タグがある場合は会話の「参照画像」で対象を選ぶ。
- ローカル生成ワーカーは既存の `data/local_analysis/config.json` からOllamaの接続先、GPU設定、任意のWD14データを引き継ぐ。会話モデルは `data/local_generation/connection.json` の任意の `chatModel` で変更できる。既定は既存の `qwen3-vl:8b-instruct`。Ollamaに対象モデルが必要。
- 旧版のローカル生成ワーカーが起動したままの場合は、そのワーカー（既定のループバックポートは18890）を再起動する。Flutterを再起動しても、常駐中のワーカーは終了しない。

## 画像入力ワークフローの登録

ローカル生成設定の `presetsPath` に、既存形式のComfyUI APIワークフローを追加する。画像入力を受けるノードをワークフロー内で実際にControlNetやIP-Adapterへ接続し、各 `LoadImage` ノードの `image` を独立した `text` パラメータとして登録する。そのパラメータをプリセットの `chat.references` に宣言する。

```json
{
  "family": "sdxl",
  "promptFormat": "tags",
  "references": {
    "character": { "parameter": "character_image", "kind": "ip_adapter" },
    "pose": { "parameter": "pose_image", "kind": "controlnet" }
  }
}
```

上記はプリセットの `chat` オブジェクトの例。 `promptFormat` は `tags` または `prose`。参照の `kind` は `ip_adapter`、`controlnet`、`image`。各参照に別のLoadImageノードを使う。モデルの系列は登録したワークフローとLoRAの双方で一致させる。標準のローカルSDXLプリセットは既存のIDで認識する。

生成案の段階で、登録済みの画像参照ノード・選択肢をComfyUIに確認する。必要なノードやモデルを使えるプリセットがなければ、使用可能なテキスト生成プリセットとVLMの記述を使う。生成承認時にノード・モデル設定を再検証し、参照画像をローカルComfyUIの `input/pdf_viewer_chat` へ登録する。ControlNet・IP-Adapterの拡張やモデルの導入は各環境の構成に従う。
