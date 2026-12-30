import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:juamea/core/core.dart';

typedef _Package = ({String name, List<LicenseEntry> licenses});

/// Page des licences libres de Juamea (sans mention « Powered by Flutter »).
class LicensesPage extends StatefulWidget {
  const LicensesPage({super.key});

  static Future<void> open(BuildContext context) => Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => const LicensesPage()));

  @override
  State<LicensesPage> createState() => _LicensesPageState();
}

class _LicensesPageState extends State<LicensesPage> {
  late final Future<List<_Package>> _packages = _load();

  static Future<List<_Package>> _load() async {
    final found = <String, List<LicenseEntry>>{};
    await for (final entry in LicenseRegistry.licenses) {
      for (final name in entry.packages) {
        (found[name] ??= []).add(entry);
      }
    }
    return [
      for (final MapEntry(:key, :value) in found.entries)
        (name: key, licenses: value),
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Licences')),
      body: FutureBuilder<List<_Package>>(
        future: _packages,
        builder: (context, snapshot) {
          final packages = snapshot.data ?? const <_Package>[];
          return ListView.builder(
            primary: false,
            padding: EdgeInsets.only(
              bottom: MediaQuery.paddingOf(context).bottom + 16,
            ),
            itemCount: packages.length + 1 + (snapshot.hasData ? 0 : 1),
            itemBuilder: (context, index) {
              if (index == 0) return const _AboutHeader();
              if (!snapshot.hasData) {
                return const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              final package = packages[index - 1];
              return ListTile(
                title: Text(package.name),
                subtitle: Text(
                  MaterialLocalizations.of(
                    context,
                  ).licensesPackageDetailText(package.licenses.length),
                ),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => _LicenseDetailPage(package: package),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _AboutHeader extends StatelessWidget {
  const _AboutHeader();

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
      child: Column(
        spacing: 8,
        children: [
          Image.asset('assets/images/logo.png', width: 52, height: 52),
          Text(
            'Juamea',
            style: textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
          ),
          Text(
            'SautiLM Research',
            style: textTheme.bodyMedium?.copyWith(color: AppColors.textGrey),
          ),
        ],
      ),
    );
  }
}

class _LicenseDetailPage extends StatelessWidget {
  const _LicenseDetailPage({required this.package});

  final _Package package;

  @override
  Widget build(BuildContext context) {
    final paragraphs = <LicenseParagraph?>[
      for (final (i, license) in package.licenses.indexed) ...[
        if (i > 0) null,
        ...license.paragraphs,
      ],
    ];
    return Scaffold(
      appBar: AppBar(title: Text(package.name)),
      body: ListView.builder(
        primary: false,
        padding: EdgeInsets.fromLTRB(
          16,
          16,
          16,
          MediaQuery.paddingOf(context).bottom + 24,
        ),
        itemCount: paragraphs.length,
        itemBuilder: (context, index) {
          final p = paragraphs[index];
          if (p == null) return const Divider(height: 32);
          return Padding(
            padding: EdgeInsets.only(
              top: 8,
              left: p.indent > 0 ? p.indent * 16.0 : 0,
            ),
            child: Text(
              p.text,
              textAlign: p.indent == LicenseParagraph.centeredIndent
                  ? TextAlign.center
                  : TextAlign.start,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          );
        },
      ),
    );
  }
}
