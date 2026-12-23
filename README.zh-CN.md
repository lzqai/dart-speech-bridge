# Dart Speech Bridge

[English](README.md) · [官网项目介绍 · lzqai.com](https://lzqai.com/projects/dart-speech-bridge/) · [示例代码](example/) · [安全说明](SECURITY.md) · [项目标志](assets/logo.png) · [李洲权 Joe Lee · LZQ AI](https://lzqai.com/)

**把录音转成双语文字，让每句译文都能对上原来的说话人和时间。**

Dart Speech Bridge 是李洲权开发的纯 Dart SDK，适合做会议记录、双语字幕和语音笔记。先用 Deepgram 或 AssemblyAI 转写录音，再用 Azure Translator 或 Gemini 逐段翻译。原文和译文按分段编号配对，中间有一行空白，后面的译文也能对上原句。

可以先试试[两人会议的双语转写](example/quick_start.dart)，或看[程序重启后怎样凭任务号继续查询](example/resume_job.dart)。两个示例都用模拟数据离线运行。处理真实录音时，需要配置相应的云服务。

![Dart Speech Bridge 项目横幅](assets/banner.png)

**[v0.1.0](https://github.com/lzqai/dart-speech-bridge/releases/tag/v0.1.0)** · [MIT](LICENSE) · Dart ^3.13.0 · 运行时只依赖 `http` · 无需 Flutter

![离线演示。两位说话人的中英文逐段对照，以及重启后用任务号继续查询，无需再次上传。](assets/demo.gif)

*这段 13 秒动图根据下方两个命令行示例的输出制作，使用模拟响应。*

## 先试一段双语会议

在项目根目录安装依赖后运行以下命令。两个示例都使用模拟数据和本地 HTTP 响应，无需服务账号、麦克风或真实录音。

```sh
dart pub get
dart run example/quick_start.dart
```

```text
[0s] Speaker 1
我们什么时候发布？
When do we launch?

[3s] Speaker 2
周五下午。
Friday afternoon.
```

[快速体验](example/quick_start.dart) 通过分段编号将译文配回原文。说话人和时间戳取自转写结果，空白段保留原位置。

在第 2 秒插入一行空字幕，为什么「周五下午」可能提前一秒出现？[双语字幕对齐教程](https://lzqai.com/blog/align-bilingual-subtitles-dart/)用上面的两句对话，演示怎样让回答留在第 3 秒。

## 选择服务商

| 适配器 | 能力 | 应用需要处理的事 |
| --- | --- | --- |
| Deepgram | 一次请求返回转写结果 | 保留带结果的任务对象，再次读取在本地完成 |
| AssemblyAI | 异步转写 | 保存服务商和任务号，每次读取查询一次状态 |
| Azure Translator | 分批翻译 | 提供区域和密钥，每次请求选择一种目标语言 |
| Gemini | 结构化翻译 | 提供模型和密钥，SDK 使用临时编号代替业务编号 |

## 退出程序后继续查询

用一个尚不存在的文件名执行第一条命令，保存模拟任务后退出。第二个进程仅接受状态查询。再次用同名文件执行 `start` 会停止，原任务保留。

```sh
dart run example/resume_job.dart start demo.job.json
dart run example/resume_job.dart resume demo.job.json
```

```text
Offline start | Saved assemblyai/demo-job
Poll 1 | running
Poll 2 | succeeded
Offline resume | Friday afternoon.
```

真实任务需使用同一服务项目的凭据。[恢复示例](example/resume_job.dart) 演示了状态变化。生产环境应逐步延长轮询间隔并限制次数。遇到 `submissionUnknown` 时，先核对服务端是否已受理，再决定是否重新提交。

## 从 GitHub 安装

在应用的 `pubspec.yaml` 中指定下方版本，再运行 `dart pub get`。

```yaml
dependencies:
  speech_bridge:
    git:
      url: https://github.com/lzqai/dart-speech-bridge.git
      ref: v0.1.0
```

下面的函数在传入真实密钥并调用时会把录音发往 Deepgram。请先取得授权并了解服务费用。

```dart
import 'package:speech_bridge/speech_bridge.dart';

Future<TranscriptionUpdate> transcribe(
  AudioInput audio,
  Future<String> Function() readKey,
) async {
  final speech = DeepgramTranscriptionProvider(apiKey: readKey);
  try {
    final job = await speech.start(
      audio,
      const TranscriptionOptions(language: 'zh'),
    );
    return await speech.read(job);
  } finally {
    speech.close();
  }
}
```

使用异步服务时，先[保存任务号再查询](example/transcription.dart)。实际使用的服务由适配器实例决定。应用负责录音、队列、任务存储，并关闭自行传入的 HTTP 客户端。

译文写回前请[核对原文版本](example/translation.dart)，避免覆盖等待期间的编辑。Gemini 只接收临时分段编号和批次标识，翻译正文仍会发给服务商。

## 验证范围

运行 `dart analyze --fatal-infos` 和 `dart test`。测试使用模拟响应，验证适配器逻辑。真实接口、浏览器跨域限制、实际转写准确率和服务费用需要另行核实。不同适配器支持的语言和模型有差异。

[贡献指南](CONTRIBUTING.md) · [版本记录](CHANGELOG.md) · [隐私与凭据](SECURITY.md)

## 开源许可

[MIT](LICENSE) · Copyright © 2026 Joe Lee (LZQ AI)
