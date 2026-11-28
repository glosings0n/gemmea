import 'dart:developer' as dev;
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/services.dart';

import 'package:juamea/core/utils/text_sanitizer.dart';
import 'package:juamea/data/datasources/sqlite_helper.dart';

abstract class GemmaLocalSource {
  Future<String> evaluateCropImage(File imageFile, String prompt);
}

const String kNonLeafRejectionMessage =
    "L'image capturée ne semble pas être une feuille de plante. Veuillez reprendre une photo en ciblant clairement une feuille de votre culture.";

const String kUncertainLeafPrefix = 'DIAGNOSTIC INCERTAIN';

/// Structured result emitted by Pass-1 lightweight visual triage (SautiLM-Nuru-Agri).
class NuruVisionClassification {
  final bool isPlantLeaf;
  final bool isUncertain;
  final String cropLabel;
  final String diseaseHint;
  final String visualObservations;
  final double confidence;

  const NuruVisionClassification({
    required this.isPlantLeaf,
    this.isUncertain = false,
    required this.cropLabel,
    this.diseaseHint = '',
    this.visualObservations = '',
    this.confidence = 0.0,
  });

  factory NuruVisionClassification.fromPassOneResponse(String raw) {
    final clean = TextSanitizer.cleanLatexAndFormatting(raw).trim();
    final lower = clean.toLowerCase();

    final explicitNonLeaf = RegExp(
      r'\bis_leaf\s*:\s*(non|no|false|0)\b',
      caseSensitive: false,
    ).hasMatch(clean);
    final phraseNonLeaf = lower.contains("ne semble pas être une feuille") ||
        lower.contains("pas une feuille") ||
        lower.contains("not a leaf") ||
        lower.contains("non_plant") ||
        lower.contains("aucun végétal");

    if (explicitNonLeaf || phraseNonLeaf) {
      return const NuruVisionClassification(
        isPlantLeaf: false,
        cropLabel: 'non_plant',
        confidence: 0.9,
      );
    }

    String extractField(String key) {
      final m = RegExp(
        '^\\s*$key\\s*:\\s*(.+)\$',
        caseSensitive: false,
        multiLine: true,
      ).firstMatch(clean);
      return m?.group(1)?.trim() ?? '';
    }

    final crop = extractField('CROP');
    final disease = extractField('DISEASE');
    final symptoms = extractField('SYMPTOMS');
    final confStr = extractField('CONFIDENCE').replaceAll('%', '').trim();
    final parsedConf = double.tryParse(confStr);
    final normalizedConf = parsedConf == null
        ? 0.75
        : (parsedConf > 1.0 ? (parsedConf / 100.0).clamp(0.0, 1.0) : parsedConf.clamp(0.0, 1.0));

    return NuruVisionClassification(
      isPlantLeaf: true,
      cropLabel: crop.isNotEmpty ? crop : 'inconnue',
      diseaseHint: disease,
      visualObservations: symptoms.isNotEmpty ? symptoms : clean,
      confidence: normalizedConf,
    );
  }

  String buildRagQuery(String userPrompt) {
    const ignoredTerms = {'inconnue', 'unknown', 'sain', 'saine', 'aucune', 'non', 'none', 'non_plant'};
    final parts = <String>[];

    void addIfMeaningful(String raw) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return;
      if (ignoredTerms.contains(trimmed.toLowerCase())) return;
      parts.add(trimmed);
    }

    addIfMeaningful(cropLabel);
    addIfMeaningful(diseaseHint);

    if (parts.isEmpty) {
      final words = userPrompt
          .toLowerCase()
          .replaceAll(RegExp(r'[^\p{L}0-9\s]', unicode: true), ' ')
          .split(RegExp(r'\s+'))
          .where((w) => w.length >= 4)
          .where((w) => ![
                'fournissez',
                'analyse',
                'agronomique',
                'complète',
                'détaillée',
                'organisée',
                'selon',
                'rubriques',
                'diagnostic',
                'principal',
                'hypothèses',
                'symptômes',
                'vecteurs',
                'remèdes',
                'biologiques',
                'étape',
                'gestion',
                'irrigation',
                'action',
                'immédiat',
                'directives',
                'sources',
                'officielles',
              ].contains(w));
      parts.addAll(words.take(4));
    }

    return parts.join(' ').trim();
  }
}

/// Collaborative Pass-1 visual classifier abstraction (hosted by SautiLM-Nuru-Agri or pixel VLM triage).
abstract class NuruVisionClassifier {
  Future<NuruVisionClassification> classifyCropImage(
    Uint8List imageBytes,
    String userPromptHint,
  );
}

typedef AgronomyRagSearch = Future<List<Map<String, dynamic>>> Function(String query);
typedef CropSynthesisGenerator = Future<String> Function({
  required Uint8List imageBytes,
  required NuruVisionClassification classification,
  required String faoContext,
  required String userPrompt,
});

/// Decodes SautiLM-Nuru-Agri INT8 TFLite softmax probabilities matching `sautilm-nuru-agri.manifest.json`.
class NuruTfliteDecoder {
  NuruTfliteDecoder._();

  /// Matches `sautilm-nuru-agri.manifest.json` (`"abstention_threshold": 0.55`).
  /// Any leaf prediction below 55 % or with an ambiguous margin between top-1 and top-2
  /// emits an honest `isUncertain: true` abstention instead of forcing a wrong crop label.
  static const double defaultAbstentionThreshold = 0.55;
  static const double nonPlantRejectThreshold = 0.45;
  static const double minimumPlantClassProb = 0.30;
  static const double minimumTopTwoMargin = 0.12;

  static const List<String> labels = [
    'non_plant',
    'healthy_leaf',
    'cassava_cmd',
    'cassava_cbsd',
    'maize_rust',
    'maize_faw',
    'banana_sigatoka',
    'bean_angular_leaf_spot',
    'tomato_blight',
  ];

  static const Map<String, ({String crop, String disease, String obs})> _meta = {
    'healthy_leaf': (
      crop: 'Feuille saine',
      disease: 'Aucune maladie (Feuille Saine)',
      obs: 'Limbe foliaire uniforme sans nécrose ni chlorose détectée par SautiLM-Nuru.',
    ),
    'cassava_cmd': (
      crop: 'Manioc',
      disease: 'Mosaïque Africaine du Manioc (CMD)',
      obs: 'Marbrures chlorotiques en mosaïque vert-jaune détectées par SautiLM-Nuru-Agri.',
    ),
    'cassava_cbsd': (
      crop: 'Manioc',
      disease: 'Strie Brune du Manioc (CBSD)',
      obs: 'Chlorose nervuraire et nécrose caractéristique détectées par SautiLM-Nuru-Agri.',
    ),
    'maize_rust': (
      crop: 'Maïs',
      disease: 'Rouille Commune du Maïs (Puccinia sorghi)',
      obs: 'Pustules brun-rouille sur limbe détectées par SautiLM-Nuru-Agri.',
    ),
    'maize_faw': (
      crop: 'Maïs',
      disease: 'Chenille Légionnaire d\'Automne (FAW)',
      obs: 'Dégâts foliaires et perforations en fenêtres détectés par SautiLM-Nuru-Agri.',
    ),
    'banana_sigatoka': (
      crop: 'Banane',
      disease: 'Cercosporiose Noire du Bananier (Black Sigatoka)',
      obs: 'Stries brun-noir et nécroses foliaires caractéristiques détectées par SautiLM-Nuru-Agri.',
    ),
    'bean_angular_leaf_spot': (
      crop: 'Haricot',
      disease: 'Tache Angulaire du Haricot (Pseudocercospora griseola)',
      obs: 'Taches anguleuses brunes délimitées par les nervures détectées par SautiLM-Nuru-Agri.',
    ),
    'tomato_blight': (
      crop: 'Tomate',
      disease: 'Mildiou de la Tomate (Phytophthora infestans)',
      obs: 'Taches nécrotiques aqueuses sur feuillage détectées par SautiLM-Nuru-Agri.',
    ),
  };

  static NuruVisionClassification fromOutputProbabilities(
    List<double> probabilities, {
    double threshold = defaultAbstentionThreshold,
  }) {
    if (probabilities.length != labels.length || probabilities.isEmpty) {
      return const NuruVisionClassification(
        isPlantLeaf: false,
        cropLabel: 'non_plant',
        diseaseHint: 'Sortie tenseur SautiLM-Nuru invalide',
        confidence: 0.0,
      );
    }

    var bestIdx = 0;
    var bestProb = probabilities.first;
    var secondIdx = -1;
    var secondProb = -1.0;
    for (var i = 1; i < probabilities.length; i++) {
      final p = probabilities[i];
      if (p > bestProb) {
        secondProb = bestProb;
        secondIdx = bestIdx;
        bestProb = p;
        bestIdx = i;
      } else if (p > secondProb) {
        secondProb = p;
        secondIdx = i;
      }
    }

    final nonPlantProb = probabilities[0];
    final bestLabel = labels[bestIdx];

    // Reject as non-leaf ONLY when `non_plant` wins, `non_plant` probability is high (>= 45%),
    // or the entire distribution is flat noise (< 30% on any class).
    // Never falsely tell the farmer "Feuille non détectée" when total plant probability is high!
    if (bestLabel == 'non_plant' ||
        nonPlantProb >= nonPlantRejectThreshold ||
        bestProb < minimumPlantClassProb) {
      return NuruVisionClassification(
        isPlantLeaf: false,
        cropLabel: 'non_plant',
        diseaseHint: 'Objet non végétal ou image trop floue pour identification',
        confidence: bestProb,
      );
    }

    final info = _meta[bestLabel]!;
    final margin = secondProb >= 0 ? (bestProb - secondProb) : bestProb;
    if (bestProb < threshold || (bestProb < 0.70 && margin < minimumTopTwoMargin)) {
      final runnerUp = (secondIdx > 0 && _meta.containsKey(labels[secondIdx]))
          ? _meta[labels[secondIdx]]!.disease
          : null;
      final confPct = (bestProb * 100).round();
      final secondPct = secondProb > 0 ? (secondProb * 100).round() : 0;
      final extraHint = runnerUp != null
          ? 'Pistes visuelles non confirmées : ${info.disease} ($confPct %) vs $runnerUp ($secondPct %).'
          : 'Piste visuelle non confirmée : ${info.disease} ($confPct %).';
      return NuruVisionClassification(
        isPlantLeaf: true,
        isUncertain: true,
        cropLabel: 'Inconnue (incertain)',
        diseaseHint: 'Diagnostic incertain ($confPct %)',
        visualObservations:
            'Confiance insuffisante ($confPct %, seuil minimal 55 %). $extraHint '
            'SautiLM-Nuru-Agri reconnaît uniquement 5 cultures (Manioc, Maïs, Banane, Haricot, Tomate) sur photo directe en lumière naturelle (pas de photo d\'écran).',
        confidence: bestProb,
      );
    }

    return NuruVisionClassification(
      isPlantLeaf: true,
      isUncertain: false,
      cropLabel: info.crop,
      diseaseHint: info.disease,
      visualObservations: info.obs,
      confidence: bestProb,
    );
  }
}

typedef NativeTfliteClassifyFn = Future<List<double>?> Function(Uint8List imageBytes);

/// Runs fast SautiLM-Nuru-Agri INT8 TFLite inference inside an isolated Android `:nuru_vision`
/// process via MethodChannel (`com.musantek.juamea/nuru_vision`), keeping `libtensorflowlite_jni.so`
/// completely isolated from `libLiteRtLm.so`.
class TfliteNuruVisionClassifier implements NuruVisionClassifier {
  static const MethodChannel _channel = MethodChannel('com.musantek.juamea/nuru_vision');
  final NativeTfliteClassifyFn? _nativeInvokeOverride;
  final NuruVisionClassifier? _fallback;

  TfliteNuruVisionClassifier({
    NativeTfliteClassifyFn? nativeInvokeOverride,
    NuruVisionClassifier? fallback,
  })  : _nativeInvokeOverride = nativeInvokeOverride,
        _fallback = fallback;

  @override
  Future<NuruVisionClassification> classifyCropImage(
    Uint8List imageBytes,
    String userPromptHint,
  ) async {
    Object? nativeError;
    try {
      final probs = _nativeInvokeOverride != null
          ? await _nativeInvokeOverride(imageBytes)
          : await _channel
              .invokeMethod<List<dynamic>>('classifyCrop', {'imageBytes': imageBytes})
              .then((raw) => raw?.map((e) => (e as num).toDouble()).toList());
      if (probs != null && probs.length == NuruTfliteDecoder.labels.length) {
        return NuruTfliteDecoder.fromOutputProbabilities(probs);
      }
    } catch (e) {
      nativeError = e;
      dev.log(
        'Nuru TFLite isolated service error: $e',
        name: 'GEMMA_LOCAL_SOURCE',
      );
    }
    final fallback = _fallback;
    if (fallback != null) {
      return fallback.classifyCropImage(imageBytes, userPromptHint);
    }
    throw Exception(
      nativeError != null
          ? "Le moteur de vision SautiLM-Nuru-Agri a rencontré une erreur hors ligne : $nativeError"
          : "Le moteur de vision SautiLM-Nuru-Agri n'a pas renvoyé de classification valide.",
    );
  }
}

class GemmaLocalSourceImpl implements GemmaLocalSource {
  final NuruVisionClassifier? _customVisionClassifier;
  final AgronomyRagSearch? _customRagSearch;
  final CropSynthesisGenerator? _customSynthesisGenerator;

  GemmaLocalSourceImpl({
    NuruVisionClassifier? visionClassifier,
    AgronomyRagSearch? ragSearch,
    CropSynthesisGenerator? synthesisGenerator,
  })  : _customVisionClassifier = visionClassifier,
        _customRagSearch = ragSearch,
        _customSynthesisGenerator = synthesisGenerator;

  @override
  Future<String> evaluateCropImage(File imageFile, String prompt) async {
    try {
      if (!await imageFile.exists()) {
        throw Exception(kNonLeafRejectionMessage);
      }

      dev.log(
        "Reading image bytes for Pass-1 SautiLM-Nuru-Agri visual triage (isolated :nuru_vision process, zero LiteRT-LM init)",
        name: 'GEMMA_LOCAL_SOURCE',
      );
      final rawBytes = await imageFile.readAsBytes();

      if (rawBytes.isEmpty) {
        throw Exception(kNonLeafRejectionMessage);
      }

      // Optimize image resolution to 512px max dimension to keep IPC fast and prevent OOM.
      final imageBytes = await _optimizeImageBytes(rawBytes);

      // PASS 1 (SautiLM-Nuru-Agri INT8 TFLite in isolated :nuru_vision process).
      final classifier = _customVisionClassifier ?? TfliteNuruVisionClassifier();
      final classification = await classifier.classifyCropImage(imageBytes, prompt);
      if (!classification.isPlantLeaf) {
        dev.log(
          "Pass-1 classifier rejected non-plant image before SQLite RAG query.",
          name: 'GEMMA_LOCAL_SOURCE',
        );
        return kNonLeafRejectionMessage;
      }

      if (classification.isUncertain && _customSynthesisGenerator == null) {
        dev.log(
          "Pass-1 classifier abstained due to low confidence (${(classification.confidence * 100).round()}%).",
          name: 'GEMMA_LOCAL_SOURCE',
        );
        return buildDeterministicAgronomyReport(
          classification: classification,
          faoContext: '',
        );
      }

      // PASS 2A (Grounded Retrieval): Query SQLite FAO/IITA/NARS knowledge ONLY from visual classification.
      final faoContext = await _fetchRagContextFromClassification(classification, prompt);

      // PASS 2B (Expert Synthesis): Always render the deterministic zero-hallucination agronomy
      // card from SautiLM-Nuru-Agri + SQLite RAG unless a custom synthesis hook is injected in tests.
      // Never invokes a text-only 270M LLM with `supportImage: true`.
      final customSynth = _customSynthesisGenerator;
      final String response;
      if (customSynth != null) {
        response = await customSynth(
          imageBytes: imageBytes,
          classification: classification,
          faoContext: faoContext,
          userPrompt: prompt,
        );
      } else {
        response = buildDeterministicAgronomyReport(
          classification: classification,
          faoContext: faoContext,
        );
      }

      if (response.trim().isNotEmpty) {
        return TextSanitizer.cleanLatexAndFormatting(response);
      }
      throw Exception("L'analyse visuelle n'a renvoyé aucun résultat.");
    } catch (e, stack) {
      dev.log(
        "On-device image evaluation error",
        name: 'GEMMA_LOCAL_SOURCE',
        error: e,
        stackTrace: stack,
      );
      rethrow;
    }
  }

  /// Deterministic zero-hallucination structured agronomy card rendered strictly from
  /// SautiLM-Nuru-Agri visual triage + verified `gemmea_eac_agri.sqlite` CGIAR/IITA/NARS records.
  /// Used whenever a free-form 270M/VLM pass is unavailable or disabled for safety.
  static String buildDeterministicAgronomyReport({
    required NuruVisionClassification classification,
    required String faoContext,
  }) {
    if (!classification.isPlantLeaf) {
      return kNonLeafRejectionMessage;
    }
    final confPct = (classification.confidence * 100).clamp(0, 100).round();
    if (classification.isUncertain) {
      return '''
### $kUncertainLeafPrefix ($confPct %)
Cette image ressemble à une feuille, mais `SautiLM-Nuru-Agri` n'a pas une confiance suffisante ($confPct %, seuil requis : 55 %) pour affirmer un diagnostic fiable.

- **Détail :** ${classification.visualObservations}
- **Cultures prises en charge :** Manioc (CMD, CBSD), Maïs (Rouille, Chenille légionnaire), Banane (Cercosporiose noire), Haricot (Tache angulaire), Tomate (Mildiou) et Feuille saine.
- **Conseil :** Photographiez directement une vraie feuille au champ, bien éclairée et nette (évitez les photos d'écran d'ordinateur ou d'autres espèces végétales).
'''.trim();
    }
    final disease = classification.diseaseHint.isEmpty
        ? 'À confirmer par un agronome local'
        : classification.diseaseHint;
    final protocolsSection = faoContext.trim().isNotEmpty
        ? '''

### 2. Protocoles et remèdes vérifiés (FAO / IITA / NARS)
$faoContext'''
        : '';
    return '''
### 1. Diagnostic principal (SautiLM-Nuru-Agri)
- **Culture** : ${classification.cropLabel}
- **Maladie** : $disease
- **Niveau de confiance (TFLite INT8)** : $confPct %
- **Observations visuelles** : ${classification.visualObservations}$protocolsSection

### Note de rigueur terrain
Ce bilan repose sur la classification visuelle `SautiLM-Nuru-Agri` et les fiches agronomiques locales vérifiées. Aucun dosage chimique n'est inventé hors protocole officiel ; consultez un agronome NARS (INERA, NARO, RAB, ISABU, KALRO, TARI) en cas de doute.
'''.trim();
  }

  Future<Uint8List> _optimizeImageBytes(Uint8List inputBytes) async {
    try {
      final codec = await ui.instantiateImageCodec(
        inputBytes,
        targetWidth: 512,
      );
      final frameInfo = await codec.getNextFrame();
      final image = frameInfo.image;
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (byteData != null) {
        return byteData.buffer.asUint8List();
      }
    } catch (e) {
      dev.log("Image optimization notice: $e", name: 'GEMMA_LOCAL_SOURCE');
    }
    return inputBytes;
  }

  Future<String> _fetchRagContextFromClassification(
    NuruVisionClassification classification,
    String hint,
  ) async {
    try {
      final query = classification.buildRagQuery(hint);
      if (query.isEmpty) {
        return "AUCUNE FICHE FAO/NARS SPÉCIFIQUE RETROUVÉE (culture visuelle non identifiée avec certitude). Basez-vous strictement sur les symptômes observables et recommandez une validation par un agronome local.";
      }

      final searchFn = _customRagSearch ?? SQLiteHelper.instance.searchFAOKnowledge;
      final ragRecords = await searchFn(query);
      if (ragRecords.isEmpty) {
        return "AUCUNE FICHE FAO/NARS SPÉCIFIQUE TROUVÉE POUR '$query' DANS LA BASE SQLITE LOCALE. Ne fabriquez aucune citation ni dosage chimique ; signalez les limites et proposez de consulter un agronome ou les services INERA/NARO/RAB/ISABU/KALRO/TARI.";
      }

      final buffer = StringBuffer();
      for (int i = 0; i < ragRecords.length && i < 2; i++) {
        final r = ragRecords[i];
        final topic = (r['topic'] ?? '').toString().trim();
        final crop = (r['crop_name'] ?? '').toString().trim();
        final source = (r['source_citation'] ?? '').toString().trim();
        final content = (r['content'] ?? '').toString().replaceAll(RegExp(r'\s+'), ' ').trim();
        final remedy = (r['organic_remedy'] ?? '').toString().replaceAll(RegExp(r'\s+'), ' ').trim();
        final rawLoss = r['estimated_loss_pct'];
        final lossLabel = (rawLoss is num && rawLoss >= 0)
            ? '${rawLoss.toStringAsFixed(0)} %'
            : 'Non quantifiée (manuel CGIAR/NARS)';

        buffer.writeln('**Fiche ${i + 1} : $topic ($crop)**');
        if (source.isNotEmpty) {
          buffer.writeln('- **Source officielle :** $source');
        }
        if (content.isNotEmpty) {
          final shortContent = content.length > 360 ? '${content.substring(0, 360)}...' : content;
          buffer.writeln('- **Description :** $shortContent');
        }
        if (remedy.isNotEmpty && remedy.toLowerCase() != 'n/a') {
          buffer.writeln('- **Remède et conduite :** $remedy');
        }
        buffer.writeln('- **Perte estimée :** $lossLabel');
        buffer.writeln();
      }
      return buffer.toString().trim();
    } catch (e) {
      dev.log("Error querying SQLite RAG context: $e", name: 'GEMMA_LOCAL_SOURCE');
      return "BASE SQLITE RAG INDISPONIBLE POUR CETTE REQUÊTE : répondez prudemment à partir des observations visuelles sans inventer de référence FAO.";
    }
  }
}
