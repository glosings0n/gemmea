import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:juamea/core/services/juamea_model_manager.dart';
import 'package:juamea/data/datasources/gemma_local_source.dart';
import 'package:juamea/data/repositories/chat_repository_impl.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const nuruChannel = MethodChannel('com.musantek.juamea/nuru_vision');

  testWidgets(
    'Pixel 7 E2E: Chat (SautiLM-Jua-Agri) -> Isolated :nuru_vision TFLite -> Chat (zero SIGABRT)',
    (tester) async {
      final chatRepo = ChatRepositoryImpl();

      // 1. Verify installed SautiLM-Jua-Agri model in private vault
      final installed = await chatRepo.checkModelInstalled();
      final status = await JuameaModelManager.getLocalModelStatus();
      // ignore: avoid_print
      print('E2E_MODEL_STATUS=${jsonEncode({"installed": installed, "sizeBytes": status.sizeBytes, "path": status.path})}');
      expect(installed, isTrue, reason: 'sautilm-jua-agri.litertlm must be detected in private vault');
      expect(status.sizeBytes, greaterThan(50 * 1024 * 1024));

      // 2. Run REAL SautiLM-Jua-Agri chat inference (loads libLiteRtLm.so in main process)
      final chat1Sw = Stopwatch()..start();
      final chat1Buf = StringBuffer();
      await for (final resp in chatRepo.getGemmaResponseStream('Bonjour')) {
        if (resp is TextResponse) {
          chat1Buf.write(resp.token);
        }
      }
      chat1Sw.stop();
      final reply1 = chat1Buf.toString().trim();
      // ignore: avoid_print
      print('E2E_CHAT_1_MS=${chat1Sw.elapsedMilliseconds} REPLY=${jsonEncode(reply1)}');
      expect(reply1, isNotEmpty, reason: 'SautiLM-Jua-Agri must generate a real non-empty response');

      // 3. IMMEDIATELY AFTER loading libLiteRtLm.so, invoke isolated :nuru_vision TFLite INT8!
      // Before our fix, this exact sequence triggered instant SIGABRT via ELF symbol collision.
      final logoBytes = (await rootBundle.load('assets/images/logo.png')).buffer.asUint8List();
      final visionSw = Stopwatch()..start();
      final rawProbs = await nuruChannel.invokeMethod<List<dynamic>>(
        'classifyCrop',
        {'imageBytes': logoBytes},
      );
      visionSw.stop();
      expect(rawProbs, isNotNull, reason: 'Isolated :nuru_vision must return 9 probabilities');
      expect(rawProbs!.length, equals(9));
      final probs = rawProbs.map((e) => (e as num).toDouble()).toList();
      final sum = probs.reduce((a, b) => a + b);
      // ignore: avoid_print
      print('E2E_NURU_VISION_MS=${visionSw.elapsedMilliseconds} SUM=${sum.toStringAsFixed(4)} PROBS=${probs.map((p) => p.toStringAsFixed(3)).toList()}');
      expect(sum, closeTo(1.0, 0.05));

      // 4. Also exercise full GemmaLocalSourceImpl.evaluateCropImage() on a real temp PNG file
      final tmpFile = File('${Directory.systemTemp.path}/pixel7_e2e_scan.png');
      await tmpFile.writeAsBytes(logoBytes, flush: true);
      final e2eScanSw = Stopwatch()..start();
      final scanOutput = await GemmaLocalSourceImpl().evaluateCropImage(
        tmpFile,
        'Analyser cette culture',
      );
      e2eScanSw.stop();
      if (await tmpFile.exists()) {
        await tmpFile.delete();
      }
      // ignore: avoid_print
      print('E2E_SCAN_FULL_MS=${e2eScanSw.elapsedMilliseconds} OUTPUT_LEN=${scanOutput.length}');
      expect(scanOutput.trim(), isNotEmpty);

      // 5. Run a SECOND real SautiLM-Jua-Agri chat turn right after vision scan (Chat -> Scan -> Chat)
      final chat2Sw = Stopwatch()..start();
      final chat2Buf = StringBuffer();
      await for (final resp in chatRepo.getGemmaResponseStream('Comment traiter la mosaique du manioc ?')) {
        if (resp is TextResponse) {
          chat2Buf.write(resp.token);
        }
      }
      chat2Sw.stop();
      final reply2 = chat2Buf.toString().trim();
      // ignore: avoid_print
      print('E2E_CHAT_2_MS=${chat2Sw.elapsedMilliseconds} REPLY=${jsonEncode(reply2)}');
      expect(reply2, isNotEmpty, reason: 'Second chat turn after vision scan must succeed cleanly');
    },
  );
}
