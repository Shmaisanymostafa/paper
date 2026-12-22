// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;

import 'line_recognizer.dart';
import 'page_reader.dart';

/// Reads text from page images in the background, on this device. The models
/// are loaded once and used until [close].
class TextReader {
  TextReader._(this._isolate, this._requests, this._replies) {
    _subscription = _replies.listen(_onReply);
  }

  final Isolate _isolate;
  final SendPort _requests;
  final Stream<Object?> _replies;
  late final StreamSubscription<Object?> _subscription;
  Completer<List<OcrLine>>? _pending;
  void Function(double)? _onProgress;
  bool _closed = false;

  static const languages = ['ara', 'eng'];

  static Future<TextReader> start() async => startWith([
    for (final name in languages)
      (await rootBundle.load('assets/ocr/$name.traineddata')).buffer
          .asUint8List(),
  ]);

  static Future<TextReader> startWith(List<Uint8List> models) async {
    final port = ReceivePort();
    final replies = port.asBroadcastStream();
    final ready = replies.first;
    final isolate = await Isolate.spawn(
      _work,
      (port.sendPort, models),
      onError: port.sendPort,
      onExit: port.sendPort,
    );
    final first = await ready;
    if (first is! SendPort) {
      port.close();
      throw StateError('Text recognition could not start.');
    }
    return TextReader._(isolate, first, replies);
  }

  /// One page at a time. Throws a [StateError] when closed meanwhile.
  Future<List<OcrLine>> read(
    GrayImage page, {
    void Function(double)? progress,
  }) {
    if (_closed || _pending != null) throw StateError('Not ready.');
    final pending = _pending = Completer<List<OcrLine>>();
    _onProgress = progress;
    _requests.send((
      page.width,
      page.height,
      TransferableTypedData.fromList([page.pixels]),
    ));
    return pending.future;
  }

  void _onReply(Object? message) {
    if (message is double) {
      _onProgress?.call(message);
      return;
    }
    final pending = _pending;
    _pending = null;
    if (pending == null || pending.isCompleted) return;
    if (message is List<OcrLine>) {
      pending.complete(message);
    } else {
      pending.completeError(StateError('Text recognition stopped.'));
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _isolate.kill(priority: Isolate.immediate);
    unawaited(_subscription.cancel());
    _onReply(null);
  }

  static void _work((SendPort, List<Uint8List>) start) {
    final (reply, models) = start;
    final reader = PageReader([
      for (final model in models) LineRecognizer.parse(model),
    ]);
    final requests = ReceivePort();
    reply.send(requests.sendPort);
    requests.listen((message) {
      final (width, height, data) =
          message as (int, int, TransferableTypedData);
      reply.send(
        reader.read(
          GrayImage(width, height, data.materialize().asUint8List()),
          onProgress: reply.send,
        ),
      );
    });
  }
}
