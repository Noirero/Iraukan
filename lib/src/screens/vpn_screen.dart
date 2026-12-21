import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../providers/proxy_provider.dart';
import '../services/proxy_config.dart';
import '../services/vpn_controller.dart';
import '../widgets/settings_section.dart';

String _text(BuildContext context, String id, String en) =>
    Localizations.localeOf(context).languageCode == 'id' ? id : en;

String vpnProxyNotice(BuildContext context) => _text(
  context,
  'Matikan VPN Hiraukan sebelum mengganti proxy.',
  'Turn off Hiraukan VPN before changing the proxy.',
);

String _title(BuildContext context) => _text(context, 'VPN Hiraukan', 'Hiraukan VPN');

String _status(BuildContext context, VpnController vpn) {
  final name = vpn.profiles[vpn.selected] ?? '';
  return switch (vpn.phase) {
    VpnPhase.off => _text(context, 'VPN Mati', 'VPN off'),
    VpnPhase.connecting =>
      vpn.checking
          ? _text(context, 'Menyambung…', 'Connecting…')
          : _text(context, 'Memutus koneksi…', 'Disconnecting…'),
    VpnPhase.connected => _text(context, 'VPN Tersambung lewat $name', 'VPN connected via $name'),
    VpnPhase.failed => _text(context, 'VPN Gagal', 'VPN failed'),
  };
}

class VpnTile extends StatelessWidget {
  const VpnTile({super.key, this.onReturn});
  final VoidCallback? onReturn;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: VpnController.instance,
    builder: (context, _) => SettingsNavigationTile(
      icon: Icons.shield_outlined,
      title: _title(context),
      subtitle: '${_status(context, VpnController.instance)} · WireGuard',
      onTap: () async {
        await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const VpnScreen()));
        onReturn?.call();
      },
    ),
  );
}

class VpnScreen extends ConsumerWidget {
  const VpnScreen({super.key});

  static const notification = MethodChannel('hiraukan/vpn-notification');

  static void openFromNotification(GlobalKey<NavigatorState> navigator) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Back goes to Home, never a duplicate VPN page or an old browser tab.
      navigator.currentState?.pushAndRemoveUntil(
        PageRouteBuilder<void>(
          pageBuilder: (_, _, _) => const VpnScreen(),
          transitionDuration: Duration.zero,
        ),
        (route) => route.isFirst,
      );
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  String _error(BuildContext context, String? code) {
    String t(String id, String en) => _text(context, id, en);
    return switch (code) {
      'permission' => t(
        'Izin VPN belum diberikan. Coba lagi dan izinkan di Android.',
        'VPN permission was not granted. Retry and allow it in Android.',
      ),
      'key' => t(
        'Kunci WireGuard tidak ada atau rusak. Unduh ulang config.',
        'Missing or invalid WireGuard key. Download the config again.',
      ),
      'address' => t('Address harus memuat alamat IPv4.', 'Address must include an IPv4 address.'),
      'dns' => t(
        'Gunakan alamat IP DNS dari penyedia VPN.',
        'Use the DNS IP address from your VPN provider.',
      ),
      'endpoint' => t(
        'Endpoint harus berupa alamat IP dan port, bukan nama host.',
        'Endpoint must be an IP address and port, not a hostname.',
      ),
      'routes' => t(
        'Gunakan satu server dengan AllowedIPs 0.0.0.0/0 dan ::/0 untuk IPv6, tanpa aturan per aplikasi.',
        'Use one server with AllowedIPs 0.0.0.0/0 and ::/0 for IPv6, without app rules.',
      ),
      'format' => t(
        'Periksa bagian [Interface] dan [Peer] di file WireGuard.',
        'Check the [Interface] and [Peer] sections of the WireGuard file.',
      ),
      'label' => t(
        'Masukkan nama singkat tanpa kunci atau isi config.',
        'Enter a short label without keys or config text.',
      ),
      'active' => t(
        'Matikan VPN dahulu untuk menghapus config ini.',
        'Turn off the VPN before deleting this config.',
      ),
      'import' || 'clipboard' => t(
        'File atau teks tidak terbaca. Pilih file .conf atau salin isinya dahulu.',
        'Cannot read the file or text. Choose a .conf file or copy its contents first.',
      ),
      'storage' => t(
        'Penyimpanan aman tidak dapat diakses. Buka kunci HP dan coba lagi.',
        'Secure storage is unavailable. Unlock the device and retry.',
      ),
      'check' => t(
        'IP tidak dapat diperiksa. Periksa jaringan atau pilih config lain.',
        'Could not verify the IP. Check your network or choose another config.',
      ),
      'route' => t(
        'Rute VPN belum aman. Periksa proxy Android dan config VPN.',
        'Could not secure the VPN route. Check the Android proxy and VPN config.',
      ),
      'service' => t(
        'Android tidak dapat mengubah koneksi VPN. Buka kembali aplikasi dan coba lagi.',
        'Android could not change the VPN connection. Reopen the app and retry.',
      ),
      _ => t(
        'Koneksi VPN terputus. Periksa jaringan dan VPN lain.',
        'VPN disconnected. Check your network and other VPNs.',
      ),
    };
  }

  Future<void> _name(BuildContext context, String action, [String? id]) async {
    final vpn = VpnController.instance;
    var label = vpn.profiles[id] ?? '';
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(_text(context, 'Negara atau nama config', 'Country or config name')),
        content: TextFormField(
          initialValue: label,
          onChanged: (value) => label = value,
          autofocus: true,
          maxLength: 80,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          decoration: InputDecoration(
            hintText: _text(context, 'Contoh: Jepang', 'Example: Japan'),
            helperText: _text(
              context,
              'Nama saja, jangan tempel kunci di sini.',
              'Label only. Never paste keys here.',
            ),
            helperMaxLines: 5,
          ),
        ),
        actions: [
          TextButton(
            onPressed: Navigator.of(context).pop,
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, label.trim()),
            child: Text(switch (action) {
              'file' => _text(context, 'Pilih file', 'Choose file'),
              'paste' => _text(context, 'Baca papan klip', 'Read clipboard'),
              _ => _text(context, 'Simpan', 'Save'),
            }),
          ),
        ],
      ),
    );
    if (name == null || !context.mounted) return;
    await vpn.run(action, id: id, name: name);
  }

  Future<void> _delete(BuildContext context, String id) async {
    final vpn = VpnController.instance;
    final active = vpn.wanted && id == vpn.selected;
    final label = active
        ? _text(context, 'Matikan VPN dan hapus', 'Turn off VPN and delete')
        : _text(context, 'Hapus', 'Delete');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text('$label · ${vpn.profiles[id]}?'),
        content: Text(
          _text(
            context,
            'Perlu impor ulang untuk menggunakannya lagi.',
            'You will need to import this config again.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: Navigator.of(context).pop,
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(label)),
        ],
      ),
    );
    if (confirmed != true) return;
    if (active) await vpn.run('off');
    if (!active || !vpn.wanted) await vpn.run('delete', id: id);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final vpn = VpnController.instance;
    final direct = ref.watch(proxySettingsProvider).mode == ProxyMode.direct;
    String t(String id, String en) => _text(context, id, en);
    return SettingsSubpageScaffold(
      title: _title(context),
      body: ListenableBuilder(
        listenable: vpn,
        builder: (context, _) {
          final ready = !vpn.busy;
          final failed = vpn.phase == VpnPhase.failed;
          final canConnect = ready && direct && vpn.profiles.containsKey(vpn.selected);
          final checked = vpn.checked?.toLocal();
          return SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  t(
                    'Jika jaringan memblokir sumber ASMR, gunakan config WireGuard milikmu. Hiraukan tidak memiliki server VPN sendiri.',
                    'If your network blocks ASMR sources, use your own WireGuard config. Hiraukan has no VPN servers.',
                  ),
                ),
                const SizedBox(height: 12),
                SettingsSectionCard(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                _status(context, vpn),
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                            ),
                            Semantics(
                              label: _title(context),
                              child: Switch(
                                value: vpn.phase == VpnPhase.connected,
                                onChanged: ready && (vpn.phase == VpnPhase.connected || canConnect)
                                    ? (on) => on ? vpn.run('connect', id: vpn.selected) : vpn.run('off')
                                    : null,
                              ),
                            ),
                          ],
                        ),
                        if (vpn.phase == VpnPhase.connecting) const LinearProgressIndicator(),
                        if (vpn.reason != null || failed) Text(_error(context, vpn.reason)),
                        if (failed) ...[
                          Text(
                            t(
                              'Tunnel tidak tersambung. Koneksi aplikasi tetap diblokir. Coba lagi atau matikan perlindungan VPN.',
                              'Tunnel disconnected. App traffic remains blocked. Retry or turn off VPN protection.',
                            ),
                          ),
                          FilledButton(
                            onPressed: canConnect ? () => vpn.run('connect', id: vpn.selected) : null,
                            child: Text(t('Coba lagi', 'Retry')),
                          ),
                          OutlinedButton(
                            onPressed: ready ? () => vpn.run('off') : null,
                            child: Text(t('Matikan VPN', 'Turn off VPN')),
                          ),
                        ],
                        if (!direct) ...[
                          Text(
                            t(
                              'VPN dan cek IP memerlukan mode proxy Langsung. Sistem dan Manual hanya tersedia saat VPN mati.',
                              'VPN and IP checks require Direct proxy mode. System and Manual are available only with VPN off.',
                            ),
                          ),
                          if (!vpn.wanted)
                            OutlinedButton(
                              onPressed: ready
                                  ? () => ref.read(proxySettingsProvider.notifier).setMode(ProxyMode.direct)
                                  : null,
                              child: Text(t('Ubah proxy ke Langsung', 'Switch proxy to Direct')),
                            ),
                        ],
                        const Divider(height: 28),
                        Text(
                          t('IP publik dan negara', 'Public IP and country'),
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        if (vpn.checking)
                          Text(t('Memeriksa…', 'Checking…'))
                        else if (vpn.ip != null && checked != null)
                          Text(
                            '${vpn.ip} · ${vpn.country}\n${t('Diperiksa', 'Checked')} ${MaterialLocalizations.of(context).formatShortDate(checked)} · ${TimeOfDay.fromDateTime(checked).format(context)}',
                          )
                        else
                          Text(t('Belum terverifikasi', 'Not verified')),
                        OutlinedButton(
                          onPressed: ready && direct && !failed ? () => vpn.run('check') : null,
                          child: Text(t('Cek IP ulang', 'Check IP again')),
                        ),
                        Text(
                          t(
                            'Cloudflare melihat IP saat dicek, saat menyambung dan tiap menit selama VPN aktif. Config tidak dikirim.',
                            'Cloudflare sees your IP on checks, on connection and every minute while active. Your config is never sent.',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(t('Negara / config', 'Country / config'), style: Theme.of(context).textTheme.titleLarge),
                Text(
                  t(
                    'Satu config untuk satu negara. Nama dapat diubah. Config hanya disimpan di HP ini dan tidak masuk backup.',
                    'One config per country. Labels are editable. Configs stay on this device and are excluded from backups.',
                  ),
                ),
                if (vpn.profiles.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      t(
                        'Belum ada config. Impor file atau ikuti panduan Proton di bawah.',
                        'No configs yet. Import a file or follow the Proton guide below.',
                      ),
                    ),
                  ),
                for (final item in vpn.profiles.entries)
                  SettingsSectionCard(
                    child: Column(
                      children: [
                        SettingsListTile(
                          icon: vpn.selected == item.key
                              ? Icons.radio_button_checked
                              : Icons.radio_button_off,
                          title: item.value,
                          subtitle: vpn.selected == item.key
                              ? t(
                                  'Terpilih · ${failed ? 'Gagal' : 'Siap'}',
                                  'Selected · ${failed ? 'Failed' : 'Ready'}',
                                )
                              : t('Siap', 'Ready'),
                          onTap: ready && vpn.selected != item.key
                              ? () => vpn.run(vpn.wanted ? 'connect' : 'select', id: item.key)
                              : null,
                        ),
                        Wrap(
                          children: [
                            TextButton(
                              onPressed: ready ? () => _name(context, 'rename', item.key) : null,
                              child: Text(t('Ubah label', 'Rename')),
                            ),
                            TextButton(
                              onPressed: ready ? () => _delete(context, item.key) : null,
                              child: Text(t('Hapus', 'Delete')),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                if (vpn.problem != null)
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      _error(context, vpn.problem),
                      style: TextStyle(color: Theme.of(context).colorScheme.error),
                    ),
                  ),
                FilledButton(
                  style: FilledButton.styleFrom(padding: const EdgeInsets.all(12)),
                  onPressed: ready ? () => _name(context, 'file') : null,
                  child: Text(t('Impor file config (.conf)', 'Import config file (.conf)'), textAlign: TextAlign.center),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(padding: const EdgeInsets.all(12)),
                  onPressed: ready ? () => _name(context, 'paste') : null,
                  child: Text(t('Tempel config manual', 'Paste config manually'), textAlign: TextAlign.center),
                ),
                const SizedBox(height: 8),
                Text(
                  t(
                    'Salin isi config sebelum menempel. Bersihkan papan klip setelahnya.',
                    'Copy the config before pasting. Clear the clipboard afterwards.',
                  ),
                ),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: Text(t('Panduan ambil config Proton gratis', 'Get a free Proton config')),
                  children: [
                    Text(
                      t(
                        '1. Masuk di account.protonvpn.com dengan akun gratis. Buka Downloads, lalu WireGuard configuration.\n2. Beri nama, pilih Android dan server yang tersedia untuk paket Free. Tekan Create.\n3. Tekan Download. Kembali ke sini dan impor file .conf. Jaga kerahasiaan file asli.',
                        '1. Sign in at account.protonvpn.com with a free account. Open Downloads, then WireGuard configuration.\n2. Name the config, choose Android and an available Free server, then select Create.\n3. Select Download. Return here and import the .conf file. Keep the original file private.',
                      ),
                    ),
                    TextButton(
                      onPressed: () async {
                        final url = Uri.https('protonvpn.com', '/support/wireguard-configurations');
                        try {
                          if (await launchUrl(url, mode: LaunchMode.externalApplication)) return;
                        } catch (_) {}
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$url')));
                        }
                      },
                      child: Text(
                        t(
                          'Buka panduan resmi Proton di browser',
                          'Open the official Proton guide in your browser',
                        ),
                      ),
                    ),
                  ],
                ),
                Text(
                  t(
                    'VPN lain dapat menggantikan VPN Hiraukan. Browser tautan dan unduhan dari browser memakai jaringan di luar tunnel Hiraukan. Saat rute berubah, lanjutkan pemutaran online dan unduhan secara manual.',
                    'Another VPN can replace Hiraukan VPN. The link browser and its downloads use a network outside the Hiraukan tunnel. Resume streaming and downloads manually after a route change.',
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
