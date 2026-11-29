// 语音输入（v0.49.0）。
//
// 用 Android 系统的 SpeechRecognizer，不另备语音 API Key。
// 听写过程中的文字怎么拼进输入框，由 [joinDictation] 决定，方便单测。
import 'dart:async';

import 'package:flutter/services.dart';

/// 把已经打好的字和正在听的字拼在一起。中文之间不加空格。
String joinDictation(String committed, String heard) {
  final spoken = heard.trim();
  if (spoken.isEmpty) return committed;
  if (committed.isEmpty) return spoken;
  if (committed.endsWith(' ') || committed.endsWith('\n')) {
    return '$committed$spoken';
  }
  final needsSpace = RegExp(r'[A-Za-z0-9]$').hasMatch(committed) &&
      RegExp(r'^[A-Za-z0-9]').hasMatch(spoken);
  return needsSpace ? '$committed $spoken' : '$committed$spoken';
}

class Dictation {
  const Dictation({required this.committed, this.partial = ''});

  /// 开始听之前输入框里的字，加上已经确认的句子。
  final String committed;

  /// 这一句还在变的临时结果。
  final String partial;

  String get text => joinDictation(committed, partial);

  Dictation preview(String heard) => Dictation(committed: committed, partial: heard);

  /// 一句说完：收进 committed，清掉临时结果。
  Dictation commit(String heard) =>
      Dictation(committed: joinDictation(committed, heard));
}

class SpeechEvent {
  const SpeechEvent(this.text, {required this.isFinal, this.error});

  final String text;
  final bool isFinal;
  final String? error;
}

/// 系统语音识别。测试里用假实现，真机走 [ChannelSpeechInput]。
abstract class SpeechInput {
  Future<bool> isAvailable();

  /// 开始听。流结束表示这一轮识别停了。
  Stream<SpeechEvent> listen({String locale = 'zh-CN'});

  Future<void> stop();
}

String speechErrorMessage(String? code, String? fallback) {
  switch (code) {
    case 'need_permission':
      return '需要允许麦克风，才能语音输入';
    case 'unavailable':
      return '这台手机没有系统语音输入';
    case 'no_match':
      return '没有听清，再说一次';
    case 'network':
      return '系统语音识别需要网络';
    case 'busy':
      return '语音识别正忙，稍后再试';
    default:
      return (fallback == null || fallback.trim().isEmpty)
          ? '语音输入失败'
          : fallback;
  }
}

class ChannelSpeechInput implements SpeechInput {
  ChannelSpeechInput({
    MethodChannel? methods,
    EventChannel? events,
  })  : _methods = methods ?? const MethodChannel('litetavern/speech'),
        _events = events ?? const EventChannel('litetavern/speech_events');

  final MethodChannel _methods;
  final EventChannel _events;
  StreamSubscription<dynamic>? _sub;

  @override
  Future<bool> isAvailable() async {
    try {
      final ok = await _methods.invokeMethod<bool>('isAvailable');
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  @override
  Stream<SpeechEvent> listen({String locale = 'zh-CN'}) {
    late StreamController<SpeechEvent> controller;
    controller = StreamController<SpeechEvent>(
      onListen: () async {
        _sub = _events.receiveBroadcastStream().listen(
          (event) {
            if (event is! Map || controller.isClosed) return;
            final text = (event['text'] ?? '').toString();
            final isFinal = event['final'] == true;
            controller.add(SpeechEvent(text, isFinal: isFinal));
            if (isFinal) controller.close();
          },
          onError: (Object error) {
            if (controller.isClosed) return;
            final platform = error is PlatformException ? error : null;
            controller.add(SpeechEvent(
              '',
              isFinal: true,
              error: speechErrorMessage(platform?.code, platform?.message ?? '$error'),
            ));
            controller.close();
          },
          onDone: () {
            if (!controller.isClosed) controller.close();
          },
        );
        try {
          await _methods.invokeMethod<void>('start', {'locale': locale});
        } on PlatformException catch (e) {
          if (!controller.isClosed) {
            controller.add(SpeechEvent(
              '',
              isFinal: true,
              error: speechErrorMessage(e.code, e.message),
            ));
            await controller.close();
          }
        }
      },
      onCancel: () async {
        await stop();
      },
    );
    return controller.stream;
  }

  @override
  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    try {
      await _methods.invokeMethod<void>('stop');
    } catch (_) {}
  }
}
