import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../utils/ui_tokens.dart';
import '../widgets/scrollable_appbar.dart';
import '../widgets/settings_section.dart';
import '../../l10n/app_localizations.dart';

class AboutScreen extends StatefulWidget {
  const AboutScreen({super.key});

  @override
  State<AboutScreen> createState() => _AboutScreenState();
}

class _AboutScreenState extends State<AboutScreen> {
  static const _projectUrl = 'https://github.com/Noirero/Iraukan';
  static const _upstreamUrl = 'https://github.com/Meteor-Sage/Kikoeru-Flutter';
  late Future<_AboutData> _aboutFuture = _loadAboutData();

  Future<_AboutData> _loadAboutData() async {
    var product = 'Hiraukan';
    var version = 'Unknown';
    var buildNumber = '';
    try {
      final info = await PackageInfo.fromPlatform();
      if (info.packageName == 'com.noirero.hiraukan.beta') {
        product = 'Hiraukan Beta';
      }
      version = info.version;
      buildNumber = info.buildNumber;
    } catch (error, stackTrace) {
      debugPrint('AboutScreen: failed to load app version: $error');
      debugPrint(stackTrace.toString());
    }

    var licenseText = 'Failed to load LICENSE';
    try {
      final raw = await rootBundle.loadString('LICENSE');
      licenseText = raw.trim().isEmpty ? 'LICENSE is empty' : raw.trim();
    } catch (error, stackTrace) {
      debugPrint('AboutScreen: failed to load license: $error');
      debugPrint(stackTrace.toString());
    }

    return _AboutData(
      product: product,
      version: version,
      buildNumber: buildNumber,
      license: licenseText,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: ScrollableAppBar(
        title: Text(S.of(context).aboutTitle, style: UiTextStyles.pageTitle),
      ),
      body: FutureBuilder<_AboutData>(
        future: _aboutFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }

          if (!snapshot.hasData) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.sentiment_dissatisfied, size: 48),
                    const SizedBox(height: 12),
                    Text(S.of(context).failedToLoadAbout),
                    const SizedBox(height: 16),
                    ElevatedButton(
                      onPressed: () {
                        setState(() {
                          _aboutFuture = _loadAboutData();
                        });
                      },
                      child: Text(S.of(context).retry),
                    ),
                  ],
                ),
              ),
            );
          }

          final data = snapshot.data!;
          final versionLabel = data.buildNumber.isNotEmpty
              ? '${data.version} (${data.buildNumber})'
              : data.version;

          final primaryColor = Theme.of(context).colorScheme.primary;
          final id = Localizations.localeOf(context).languageCode == 'id';
          final updateMessage = id
              ? 'Pembaruan Hiraukan belum tersedia melalui aplikasi.'
              : 'Hiraukan updates are not yet available through the app.';

          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              SettingsSectionCard(
                child: SettingsListTile(
                  icon: Icons.verified,
                  iconColor: primaryColor,
                  title: data.product,
                  subtitle: '${S.of(context).versionInfo}: $versionLabel',
                ),
              ),
              const SizedBox(height: 16),
              SettingsSectionCard(
                child: SettingsListTile(
                  icon: Icons.system_update,
                  iconColor: primaryColor,
                  title: S.of(context).checkUpdate,
                  subtitle: updateMessage,
                  onTap: () {
                    ScaffoldMessenger.of(context)
                      ..hideCurrentSnackBar()
                      ..showSnackBar(SnackBar(content: Text(updateMessage)));
                  },
                ),
              ),
              const SizedBox(height: 16),
              SettingsSectionCard(
                child: SettingsListTile(
                  icon: Icons.link,
                  iconColor: primaryColor,
                  title: S.of(context).projectRepo,
                  subtitle: _projectUrl,
                  trailing: const Icon(Icons.open_in_new),
                  onTap: () => _openUrl(_projectUrl),
                ),
              ),
              const SizedBox(height: 16),
              SettingsSectionCard(
                child: SettingsListTile(
                  icon: Icons.person_outline,
                  iconColor: primaryColor,
                  title: id ? 'Kredit proyek asal' : 'Upstream project credit',
                  subtitle: 'KikoFlu / Kikoeru-Flutter · Meteor-Sage',
                  trailing: const Icon(Icons.open_in_new),
                  onTap: () => _openUrl(_upstreamUrl),
                ),
              ),
              const SizedBox(height: 16),
              SettingsSectionCard(
                child: SettingsListTile(
                  icon: Icons.gavel_outlined,
                  iconColor: primaryColor,
                  title: S.of(context).openSourceLicense,
                  subtitle: 'LICENSE',
                  trailing: const Icon(Icons.arrow_forward_ios),
                  onTap: () => _showLicenseDialog(data.license),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _openUrl(String urlString) async {
    try {
      final uri = Uri.parse(urlString);
      final launched = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(S.of(context).cannotOpenLink)),
        );
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(S.of(context).openLinkFailed(error.toString()))),
      );
    }
  }

  void _showLicenseDialog(String license) {
    showDialog<void>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: Text(S.of(context).openSourceLicense),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(
              child: SelectableText(license),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(S.of(context).close),
            ),
          ],
        );
      },
    );
  }
}

class _AboutData {
  final String product;
  final String version;
  final String buildNumber;
  final String license;

  const _AboutData({
    required this.product,
    required this.version,
    required this.buildNumber,
    required this.license,
  });
}
