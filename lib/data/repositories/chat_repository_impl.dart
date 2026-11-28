import 'dart:async';
import 'dart:developer' as dev;
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:juamea/core/localization/juamea_language.dart';
import 'package:juamea/core/services/gemma_engine_manager.dart';
import 'package:juamea/core/services/juamea_model_manager.dart';
import 'package:juamea/core/utils/text_sanitizer.dart';
import 'package:juamea/data/datasources/sqlite_helper.dart';
import 'package:juamea/domain/entities/eac_country_profile.dart';
import 'package:juamea/domain/repositories/chat_repository.dart';
import 'package:sautilm_sdk/sautilm_sdk.dart';

class ChatRepositoryImpl implements ChatRepository {
  static const int _contextWindowTokens = 2048;
  static const int _maxGeneratedTokens = 384;
  static const double _defaultTemperature = 0.4;
  static const int _defaultTopK = 40;
  static const double _defaultTopP = 0.92;

  static final RegExp _controlTokenRegex = RegExp(
    r'<pad>|<eos>|<bos>|<unk>|<end_of_turn>|<start_of_turn>[^\n]*\n?',
  );

  final SQLiteHelper dbHelper = SQLiteHelper.instance;
  String? _registeredModelPath;

  ChatRepositoryImpl() {
    GemmaEngineManager.setResetChatCallback(() {
      dev.log("ChatRepositoryImpl: Resetting cached registration state", name: 'CHAT_REPO_IMPL');
      _registeredModelPath = null;
    });
  }

  Future<File?> _resolveModelFile() => JuameaModelManager.resolveInstalledModelFile();

  @override
  Future<bool> checkModelInstalled() async {
    try {
      final resolved = await _resolveModelFile();
      if (resolved != null) {
        dev.log("Checked private vault model existence: true (${resolved.path})", name: 'CHAT_REPO_IMPL');
        return true;
      }
      return false;
    } catch (e, stack) {
      dev.log("Error checking model installed state", name: 'CHAT_REPO_IMPL', error: e, stackTrace: stack);
      return false;
    }
  }

  @override
  Future<void> initializeGemma(Function(double) onProgress, {bool force = false}) async {
    return GemmaEngineManager.runWithLock(() async {
      try {
        await GemmaEngineManager.ensureInitialized();

        File? targetFile = force ? null : await _resolveModelFile();

        if (targetFile == null) {
          // Verify connectivity before starting ~283 MB Hugging Face download
          try {
            final result = await InternetAddress.lookup('huggingface.co').timeout(const Duration(seconds: 5));
            if (result.isEmpty || result.first.rawAddress.isEmpty) {
              throw const SocketException('No internet connection available');
            }
          } catch (e, stack) {
            dev.log("No internet connection for model download", name: 'CHAT_REPO_IMPL', error: e, stackTrace: stack);
            throw const SocketException(
              'Une connexion Internet est nécessaire pour télécharger SautiLM-Jua-Agri (283 Mo). '
              'Le scan foliaire SautiLM-Nuru-Agri et les 2 369 fiches FAO restent disponibles 100 % hors ligne.',
            );
          }

          targetFile = await JuameaModelManager.downloadOrUpdateModel(
            onProgress: onProgress,
            force: force,
          );
        }

        // Register this local private-vault file as the active model in FlutterEdgeAi
        if (await targetFile.exists()) {
          try {
            dev.log("Installing SautiLM-Jua-Agri model from ${targetFile.path} in FlutterEdgeAi...", name: 'CHAT_REPO_IMPL');
            await FlutterEdgeAi.installModel(
              modelType: ModelType.gemmaIt,
              fileType: ModelFileType.litertlm,
            )
            .fromFile(targetFile.path)
            .install();
            dev.log("SautiLM-Jua-Agri installation completed successfully", name: 'CHAT_REPO_IMPL');
          } catch (e, stack) {
            dev.log("Model install registration note: $e", name: 'CHAT_REPO_IMPL', error: e, stackTrace: stack);
          }
        }
      } catch (e, stack) {
        dev.log("Error in initializeGemma", name: 'CHAT_REPO_IMPL', error: e, stackTrace: stack);
        rethrow;
      }
    });
  }

  @override
  Future<List<Message>> getChatMessages() async {
    try {
      dev.log("Fetching chat messages from SQLite...", name: 'CHAT_REPO_IMPL');
      final list = await dbHelper.getConversations();
      return list.map((m) => Message(
        text: m['message'] as String,
        isUser: (m['role'] as String) == 'user',
      )).toList();
    } catch (e, stack) {
      dev.log("Error getting chat messages", name: 'CHAT_REPO_IMPL', error: e, stackTrace: stack);
      return [];
    }
  }

  @override
  Future<void> saveChatMessage(Message message) async {
    try {
      dev.log("Saving chat message (isUser: ${message.isUser})...", name: 'CHAT_REPO_IMPL');
      await dbHelper.insertMessage({
        'role': message.isUser ? 'user' : 'model',
        'message': message.text,
        'timestamp': DateTime.now().toIso8601String(),
      });
    } catch (e, stack) {
      dev.log("Error saving chat message", name: 'CHAT_REPO_IMPL', error: e, stackTrace: stack);
    }
  }

  @override
  Future<void> clearChat() async {
    try {
      dev.log("Clearing chat history in SQLite...", name: 'CHAT_REPO_IMPL');
      await dbHelper.clearChat();
    } catch (e, stack) {
      dev.log("Error clearing chat history", name: 'CHAT_REPO_IMPL', error: e, stackTrace: stack);
    }
  }

  /// Builds deterministic EAC/DRC zone context + plot calculations via `sautilm_sdk`.
  @visibleForTesting
  static String buildDeterministicAgronomySupplement(
    String query, {
    String? countryCode,
  }) {
    final profile = EacCountryProfile.byCode(
      countryCode ?? SQLiteHelper.currentCountryCode,
    );
    final lines = <String>[
      'ZONE AGRONOMIQUE ACTIVE : ${profile.fullNameFr} (${profile.code}) | '
          'Institut NARS : ${profile.narsInstitute} | '
          'Régime pluviométrique : ${profile.rainfallRegimeSummary}',
    ];

    final normalized = query.replaceAll(',', '.');
    final lower = normalized.toLowerCase();

    final dimMatch = RegExp(
      r'(\d+(?:\.\d+)?)\s*m\s*(?:x|×|\*|sur)\s*(\d+(?:\.\d+)?)\s*m',
      caseSensitive: false,
    ).firstMatch(normalized);
    if (dimMatch != null &&
        (lower.contains('manioc') ||
            lower.contains('cassava') ||
            lower.contains('bouture') ||
            lower.contains('plant'))) {
      final lengthM = double.tryParse(dimMatch.group(1)!);
      final widthM = double.tryParse(dimMatch.group(2)!);
      if (lengthM != null && widthM != null && lengthM > 0 && widthM > 0) {
        final exactCuttings = AgronomyPlotCalculator.cassavaCuttings1mBy1m(
          lengthMeters: lengthM,
          widthMeters: widthM,
        );
        final withReserve = AgronomyPlotCalculator.cassavaCuttings1mBy1m(
          lengthMeters: lengthM,
          widthMeters: widthM,
          reservePct: 0.10,
        );
        lines.add(
          'CALCUL EXACT MANIOC (${lengthM}m x ${widthM}m à 1m x 1m) : '
          '$exactCuttings boutures exactes ($withReserve avec +10% de réserve de regarnissage).',
        );
      }
    }

    final neemAreaMatch = RegExp(
      r'(\d+(?:\.\d+)?)\s*(?:m2|m²)',
      caseSensitive: false,
    ).firstMatch(normalized);
    if (neemAreaMatch != null && lower.contains('neem')) {
      final area = double.tryParse(neemAreaMatch.group(1)!);
      if (area != null && area > 0) {
        final liters = AgronomyPlotCalculator.neemBiopesticideLiters(
          areaSqMeters: area,
        );
        lines.add(
          'CALCUL EXACT BIOPESTICIDE NEEM ($area m²) : $liters litres de solution foliaire prêts à pulvériser.',
        );
      }
    }

    return lines.join('\n');
  }

  @override
  Stream<ModelResponse> getGemmaResponseStream(String text, [List<Message>? history]) async* {
    yield* GemmaEngineManager.runStreamWithLock(() async* {
      await GemmaEngineManager.ensureInitialized();

      final modelFile = await _resolveModelFile();

      if (modelFile == null || !await modelFile.exists()) {
        dev.log("Model file not found locally in private vault", name: 'CHAT_REPO_IMPL');
        throw const ModelNotInstalledException();
      }

      final activeLang = JuameaLanguageX.fromCode(SQLiteHelper.currentLanguageCode);

      // Ensure the private-vault .litertlm file is registered as FlutterEdgeAi's active model.
      if (_registeredModelPath != modelFile.path) {
        try {
          dev.log(
            "Registering SautiLM-Jua-Agri (${modelFile.path}) with FlutterEdgeAi...",
            name: 'CHAT_REPO_IMPL',
          );
          await FlutterEdgeAi.installModel(
            modelType: ModelType.gemmaIt,
            fileType: ModelFileType.litertlm,
          ).fromFile(modelFile.path).install();
          _registeredModelPath = modelFile.path;
        } catch (e, stack) {
          dev.log(
            "Model registration note (continuing to getActiveModel): $e",
            name: 'CHAT_REPO_IMPL',
            error: e,
            stackTrace: stack,
          );
        }
      }

      // Attach verified FAO/NARS SQLite RAG context ONLY when matching agronomic records exist
      // for the user's message (zero canned replies, zero fake fallback text).
      final faoDocs = await dbHelper.searchFAOKnowledge(text);
      final supplement = faoDocs.isNotEmpty ? buildDeterministicAgronomySupplement(text) : '';
      final docsBlock = faoDocs.isNotEmpty
          ? faoDocs.take(2).map((d) {
              final content = (d['content'] ?? '').toString().replaceAll(RegExp(r'\s+'), ' ').trim();
              final trimmedContent = content.length > 220 ? "${content.substring(0, 220)}..." : content;
              final remedy = (d['organic_remedy'] ?? '').toString().replaceAll(RegExp(r'\s+'), ' ').trim();
              final trimmedRemedy = remedy.length > 160 ? "${remedy.substring(0, 160)}..." : remedy;
              return "- ${d['topic']}: $trimmedContent Actions: $trimmedRemedy (${d['source_citation']})";
            }).join("\n")
          : "";
      final faoContext = docsBlock.isNotEmpty ? "$supplement\n$docsBlock" : "";

      final systemPrompt = switch (activeLang) {
        JuameaLanguage.en =>
          'You are SautiLM-Jua-Agri (Juamea), an offline agronomy assistant for East Africa by SautiLM Research. Answer naturally, clearly, and practically in the user\'s language without emojis.',
        JuameaLanguage.sw =>
          'Wewe ni SautiLM-Jua-Agri (Juamea), msaidizi wa kilimo nje ya mtandao kwa Afrika Mashariki kutoka SautiLM Research. Jibu kwa uwazi na kwa lugha ya mtumiaji bila emoji.',
        JuameaLanguage.fr =>
          'Tu es SautiLM-Jua-Agri (Juamea), assistant agronome hors ligne pour l\'Afrique de l\'Est par SautiLM Research. Réponds naturellement, clairement et concrètement dans la langue de l\'utilisateur, sans emoji.',
      };

      final promptToModel = faoContext.isNotEmpty
          ? 'Contexte FAO/NARS vérifié :\n$faoContext\n\nQuestion : $text'
          : text;

      // SautiLM-Jua-Agri is a text-only 270M .litertlm bundle: NEVER pass supportImage: true.
      InferenceModel model;
      try {
        dev.log("Opening SautiLM-Jua-Agri on CPU backend (text-only, $_contextWindowTokens ctx)...", name: 'CHAT_REPO_IMPL');
        model = await FlutterEdgeAi.getActiveModel(
          supportImage: false,
          maxTokens: _contextWindowTokens,
          preferredBackend: PreferredBackend.cpu,
        );
      } catch (cpuErr, cpuStack) {
        dev.log(
          "CPU backend init failed ($cpuErr); re-registering and retrying...",
          name: 'CHAT_REPO_IMPL',
          error: cpuErr,
          stackTrace: cpuStack,
        );
        await FlutterEdgeAi.installModel(
          modelType: ModelType.gemmaIt,
          fileType: ModelFileType.litertlm,
        ).fromFile(modelFile.path).install();
        _registeredModelPath = modelFile.path;
        model = await FlutterEdgeAi.getActiveModel(
          supportImage: false,
          maxTokens: _contextWindowTokens,
          preferredBackend: PreferredBackend.cpu,
        );
      }

      final chat = await model.openChat(
        modelType: ModelType.gemmaIt,
        supportImage: false,
        systemInstruction: systemPrompt,
        temperature: _defaultTemperature,
        topK: _defaultTopK,
        topP: _defaultTopP,
        maxOutputTokens: _maxGeneratedTokens,
        enableThinking: false,
      );

      try {
        dev.log("Streaming real SautiLM-Jua-Agri inference...", name: 'CHAT_REPO_IMPL');
        await chat.addQuery(Message.text(text: promptToModel, isUser: true));

        final accumulated = StringBuffer();
        await for (final chunk in chat.generateChatResponseAsync()) {
          if (chunk is TextResponse) {
            final stripped = chunk.token.replaceAll(_controlTokenRegex, '');
            if (stripped.isEmpty) continue;
            final solved = DeterministicMathSolver.solveCalcTags(stripped);
            final cleaned = TextSanitizer.cleanLatexAndFormatting(
              solved,
              preserveWhitespace: true,
            );
            if (cleaned.isEmpty) continue;
            accumulated.write(cleaned);
            yield TextResponse(cleaned);
            if (_hasRepetitionStall(accumulated.toString())) {
              dev.log("Stopping generation early due to repetition stall.", name: 'CHAT_REPO_IMPL');
              try {
                await chat.stopGeneration();
              } catch (_) {}
              break;
            }
          } else {
            yield chunk;
          }
        }
      } catch (e, stack) {
        dev.log("Error generating chat response stream: $e", name: 'CHAT_REPO_IMPL', error: e, stackTrace: stack);
        rethrow;
      } finally {
        try {
          await chat.session.close();
        } catch (_) {}
      }
    });
  }

  static bool _hasRepetitionStall(String accumulated) {
    if (accumulated.length >= 24) {
      final tail24 = accumulated.substring(accumulated.length - 24).trim();
      if (tail24.length >= 16) {
        final matches = RegExp(RegExp.escape(tail24)).allMatches(accumulated).length;
        if (matches >= 3) return true;
      }
    }
    return false;
  }
}
