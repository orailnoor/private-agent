import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/flavor_config.dart';
import '../services/screen_automation_service.dart';
import '../widgets/compact_hub_ui.dart';

typedef AboutUriLauncher = Future<bool> Function(Uri uri);

/// Centralized GitHub repository, release, documentation, and attribution URLs.
class AboutProjectLinks {
  AboutProjectLinks._();

  static const String repositoryUrl =
      'https://github.com/nozelrosario/private-ai-agent';
  static const String releasesUrl =
      'https://github.com/nozelrosario/private-ai-agent/releases';
  static const String issuesUrl =
      'https://github.com/nozelrosario/private-ai-agent/issues';

  static const String readmeDocUrl =
      'https://github.com/nozelrosario/private-ai-agent/blob/main/README.md';
  static const String knowledgeBaseIndexUrl =
      'https://github.com/nozelrosario/private-ai-agent/blob/main/KNOWLEDGE_BASE.md';
  static const String technicalReferenceUrl =
      'https://github.com/nozelrosario/private-ai-agent/blob/main/docs/KNOWLEDGE_BASE.md';
  static const String releaseGuideUrl =
      'https://github.com/nozelrosario/private-ai-agent/blob/main/docs/CI_CD_RELEASE_GUIDE.md';

  static const String maintainerProfileUrl = 'https://github.com/nozelrosario';
  static const String originalAuthorProfileUrl = 'https://github.com/orailnoor';
  static const String originalRepositoryUrl =
      'https://github.com/orailnoor/private-agent';
  static const String techJarvesProfileUrl = 'https://github.com/techjarves';

  /// Launches [url] in an external browser (or delegates to [launcher] in tests).
  static Future<bool> launchExternal(
    BuildContext context,
    String url, {
    AboutUriLauncher? launcher,
  }) async {
    final uri = Uri.parse(url);
    var launched = false;
    try {
      if (launcher != null) {
        launched = await launcher(uri);
      } else {
        launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
    } catch (_) {
      launched = false;
    }

    if (!launched && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open $url')),
      );
    }
    return launched;
  }
}

class _AboutLinkItem {
  final String title;
  final String subtitle;
  final String url;
  final IconData icon;
  final String? badgeLabel;

  const _AboutLinkItem({
    required this.title,
    required this.subtitle,
    required this.url,
    required this.icon,
    this.badgeLabel,
  });
}

class _ContributorEntry {
  final String name;
  final String handle;
  final String role;
  final String summary;
  final String profileUrl;
  final String? secondaryLabel;
  final String? secondaryUrl;
  final bool isMaintainer;

  const _ContributorEntry({
    required this.name,
    required this.handle,
    required this.role,
    required this.summary,
    required this.profileUrl,
    this.secondaryLabel,
    this.secondaryUrl,
    this.isMaintainer = false,
  });
}

/// Dedicated About, Documentation, Releases, and Credits screen.
class AboutScreen extends StatefulWidget {
  final ScreenAutomationService? screenAutomationService;
  final AboutUriLauncher? uriLauncher;
  final AppVersionInfo? initialVersionInfo;

  const AboutScreen({
    super.key,
    this.screenAutomationService,
    this.uriLauncher,
    this.initialVersionInfo,
  });

  @override
  State<AboutScreen> createState() => _AboutScreenState();
}

class _AboutScreenState extends State<AboutScreen> {
  static const List<_AboutLinkItem> _repositoryActions = [
    _AboutLinkItem(
      title: 'Releases & Updates',
      subtitle: 'Download latest Stable & Beta APKs and view changelogs',
      url: AboutProjectLinks.releasesUrl,
      icon: Icons.system_update_rounded,
      badgeLabel: 'Updates',
    ),
    _AboutLinkItem(
      title: 'Source Repository',
      subtitle: 'nozelrosario/private-ai-agent on GitHub',
      url: AboutProjectLinks.repositoryUrl,
      icon: Icons.code_rounded,
    ),
    _AboutLinkItem(
      title: 'Report an Issue',
      subtitle: 'Submit bug reports, diagnostics, or feature requests',
      url: AboutProjectLinks.issuesUrl,
      icon: Icons.bug_report_outlined,
    ),
  ];

  static const List<_AboutLinkItem> _documentationGuides = [
    _AboutLinkItem(
      title: 'User & Setup Guide',
      subtitle: 'Free-tier LLM setup, permissions, routines & Telegram',
      url: AboutProjectLinks.readmeDocUrl,
      icon: Icons.menu_book_rounded,
      badgeLabel: 'README.md',
    ),
    _AboutLinkItem(
      title: 'Knowledge Base Index',
      subtitle: 'Architecture overview, project map & release cheatsheet',
      url: AboutProjectLinks.knowledgeBaseIndexUrl,
      icon: Icons.library_books_outlined,
      badgeLabel: 'KNOWLEDGE_BASE.md',
    ),
    _AboutLinkItem(
      title: 'Technical Reference',
      subtitle: 'Subsystems, native Android bridges, channels & schemas',
      url: AboutProjectLinks.technicalReferenceUrl,
      icon: Icons.developer_board_rounded,
      badgeLabel: 'docs/KNOWLEDGE_BASE.md',
    ),
    _AboutLinkItem(
      title: 'Release & Upgrade Guide',
      subtitle: 'Stable vs Beta channels, APK variants & upgrade rules',
      url: AboutProjectLinks.releaseGuideUrl,
      icon: Icons.verified_user_outlined,
      badgeLabel: 'docs/CI_CD_RELEASE_GUIDE.md',
    ),
  ];

  static const List<_ContributorEntry> _maintainers = [
    _ContributorEntry(
      name: 'Nozel Rosario',
      handle: '@nozelrosario',
      role: 'Maintainer',
      summary:
          'Lead developer and maintainer driving this evolved architecture, multi-trigger routines, persona memory, and CI releases.',
      profileUrl: AboutProjectLinks.maintainerProfileUrl,
      secondaryLabel: 'nozelrosario/private-ai-agent',
      secondaryUrl: AboutProjectLinks.repositoryUrl,
      isMaintainer: true,
    ),
  ];

  static const List<_ContributorEntry> _upstreamContributors = [
    _ContributorEntry(
      name: 'Orailnoor',
      handle: '@orailnoor',
      role: 'Original Creator',
      summary:
          'Created the original PrivateAgent project and Android Accessibility automation foundation.',
      profileUrl: AboutProjectLinks.originalAuthorProfileUrl,
      secondaryLabel: 'orailnoor/private-agent',
      secondaryUrl: AboutProjectLinks.originalRepositoryUrl,
    ),
    _ContributorEntry(
      name: 'Tech Jarves',
      handle: '@techjarves',
      role: 'Original Contributor',
      summary:
          'Contributed early UI modernization, overlay handoff groundwork, and model preset support.',
      profileUrl: AboutProjectLinks.techJarvesProfileUrl,
    ),
  ];

  late AppVersionInfo _versionInfo;

  @override
  void initState() {
    super.initState();
    _versionInfo = widget.initialVersionInfo ?? AppVersionInfo.fallback();
    if (widget.initialVersionInfo == null) {
      _loadVersionInfo();
    }
  }

  Future<void> _loadVersionInfo() async {
    final service = widget.screenAutomationService ?? ScreenAutomationService();
    final info = await service.getAppVersionInfo();
    if (!mounted) return;
    setState(() {
      _versionInfo = info;
    });
  }

  Future<void> _openUrl(String url) {
    return AboutProjectLinks.launchExternal(
      context,
      url,
      launcher: widget.uriLauncher,
    );
  }

  Future<void> _copyBuildInfo() async {
    final channelLabel = FlavorConfig.isBeta ? 'Beta' : 'Stable';
    final payload =
        '${FlavorConfig.appName} ${_versionInfo.formattedVersion} • '
        '$channelLabel • ${_versionInfo.packageName}';
    await Clipboard.setData(ClipboardData(text: payload));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Build info copied to clipboard')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = HubPalette.of(context);
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          'About ${FlavorConfig.appName}',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
      body: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(overscroll: false),
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(
            parent: ClampingScrollPhysics(),
          ),
          padding: EdgeInsets.fromLTRB(16, 12, 16, 32 + bottomInset),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildHeroCard(palette),
                  const SizedBox(height: 16),
                  _buildSectionCard(
                    palette: palette,
                    icon: Icons.rocket_launch_outlined,
                    title: 'Updates & Repository',
                    subtitle: 'Check for new releases or browse source code',
                    child: _buildLinkList(palette, _repositoryActions),
                  ),
                  const SizedBox(height: 16),
                  _buildSectionCard(
                    palette: palette,
                    icon: Icons.menu_book_rounded,
                    title: 'Help & Documentation',
                    subtitle:
                        'Guides and technical docs hosted in this repository',
                    child: _buildLinkList(palette, _documentationGuides),
                  ),
                  const SizedBox(height: 16),
                  _buildCreditsCard(palette),
                  const SizedBox(height: 16),
                  _buildLicensesFooter(palette),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeroCard(HubPalette palette) {
    final isBeta = FlavorConfig.isBeta;
    final channelLabel = isBeta ? 'BETA CHANNEL' : 'STABLE CHANNEL';
    final channelFg = isBeta ? palette.warningFg : palette.successFg;
    final channelBg = isBeta ? palette.warningBg : palette.successBg;

    return CompactCard(
      borderRadius: 20,
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: palette.borderSubtle, width: 1.2),
                ),
                child: _buildAppLogo(palette, size: 64, radius: 17),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          FlavorConfig.appName,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.3,
                            color: palette.textPrimary,
                          ),
                        ),
                        MicroMetaPill(
                          icon: isBeta
                              ? Icons.science_outlined
                              : Icons.verified_outlined,
                          label: channelLabel,
                          fg: channelFg,
                          bg: channelBg,
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Privacy-first autonomous Android automation agent powered by OpenAI-compatible LLMs and native Android Accessibility.',
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.4,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              MicroMetaPill(
                icon: Icons.tag_rounded,
                label: _versionInfo.formattedVersion,
                fg: palette.accentFg,
                bg: palette.accentBg,
                monospace: true,
              ),
              MicroMetaPill(
                icon: Icons.android_rounded,
                label: _versionInfo.packageName,
                fg: palette.textSecondary,
                bg: palette.neutralChipBg,
                monospace: true,
              ),
              MicroMetaPill(
                icon: Icons.copy_rounded,
                label: 'Copy Build Info',
                fg: palette.infoFg,
                bg: palette.infoBg,
                onTap: _copyBuildInfo,
              ),
            ],
          ),
          const SizedBox(height: 18),
          LayoutBuilder(
            builder: (context, constraints) {
              final releasesButton = FilledButton.icon(
                onPressed: () => _openUrl(AboutProjectLinks.releasesUrl),
                icon: const Icon(Icons.system_update_rounded, size: 18),
                label: const Text('Releases'),
              );
              final repoButton = OutlinedButton.icon(
                onPressed: () => _openUrl(AboutProjectLinks.repositoryUrl),
                icon: const Icon(Icons.code_rounded, size: 18),
                label: const Text('GitHub Repo'),
              );

              if (constraints.maxWidth < 290) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    releasesButton,
                    const SizedBox(height: 8),
                    repoButton,
                  ],
                );
              }

              return Row(
                children: [
                  Expanded(child: releasesButton),
                  const SizedBox(width: 10),
                  Expanded(child: repoButton),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildSectionCard({
    required HubPalette palette,
    required IconData icon,
    required String title,
    required String subtitle,
    required Widget child,
  }) {
    return CompactCard(
      borderRadius: 20,
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: palette.accentBg,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: palette.accentFg, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: palette.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          child,
        ],
      ),
    );
  }

  Widget _buildLinkList(HubPalette palette, List<_AboutLinkItem> items) {
    return Column(
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0)
            Divider(height: 1, thickness: 1, color: palette.borderSubtle),
          _buildLinkRow(palette, items[i]),
        ],
      ],
    );
  }

  Widget _buildLinkRow(HubPalette palette, _AboutLinkItem item) {
    return InkWell(
      onTap: () => _openUrl(item.url),
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: palette.surfaceInset,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: palette.borderSubtle),
              ),
              child: Icon(item.icon, size: 18, color: palette.accentFg),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        item.title,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: palette.textPrimary,
                        ),
                      ),
                      if (item.badgeLabel != null)
                        MicroMetaPill(
                          label: item.badgeLabel!,
                          fg: palette.infoFg,
                          bg: palette.infoBg,
                          monospace: item.badgeLabel!.endsWith('.md'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    item.subtitle,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.35,
                      color: palette.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Icon(
                Icons.open_in_new_rounded,
                size: 16,
                color: palette.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCreditsCard(HubPalette palette) {
    return _buildSectionCard(
      palette: palette,
      icon: Icons.groups_outlined,
      title: 'Credits & Attribution',
      subtitle: 'Maintainer and original open-source contributors',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildSubgroupLabel(palette, 'MAINTAINER & CURRENT EVOLUTION'),
          const SizedBox(height: 8),
          for (final entry in _maintainers) ...[
            _buildContributorTile(palette, entry),
            const SizedBox(height: 14),
          ],
          _buildSubgroupLabel(palette, 'UPSTREAM ORIGIN & ORIGINAL CONTRIBUTORS'),
          const SizedBox(height: 8),
          for (var i = 0; i < _upstreamContributors.length; i++) ...[
            if (i > 0) const SizedBox(height: 10),
            _buildContributorTile(palette, _upstreamContributors[i]),
          ],
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: palette.surfaceInset,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: palette.borderSubtle),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.history_edu_rounded,
                  size: 16,
                  color: palette.textSecondary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Independently maintained and evolved for ongoing feature development, honoring the original PrivateAgent creators and their GitHub work.',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.4,
                      color: palette.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSubgroupLabel(HubPalette palette, String text) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 10.5,
        fontWeight: FontWeight.w800,
        letterSpacing: 1.1,
        color: palette.accentFg,
      ),
    );
  }

  Widget _buildContributorTile(HubPalette palette, _ContributorEntry entry) {
    final roleFg = entry.isMaintainer ? palette.accentFg : palette.tealFg;
    final roleBg = entry.isMaintainer ? palette.accentBg : palette.tealBg;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: palette.surfaceInset,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: entry.isMaintainer
              ? palette.borderActive.withValues(alpha: 0.45)
              : palette.borderSubtle,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: roleBg,
                child: Text(
                  entry.name.substring(0, 1).toUpperCase(),
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: roleFg,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          entry.name,
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: palette.textPrimary,
                          ),
                        ),
                        Text(
                          entry.handle,
                          style: TextStyle(
                            fontSize: 12,
                            fontFamily: 'monospace',
                            color: palette.textSecondary,
                          ),
                        ),
                        MicroMetaPill(
                          label: entry.role,
                          fg: roleFg,
                          bg: roleBg,
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      entry.summary,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.38,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              MicroMetaPill(
                icon: Icons.person_outline_rounded,
                label: 'GitHub Profile',
                fg: palette.accentFg,
                bg: palette.accentBg,
                onTap: () => _openUrl(entry.profileUrl),
              ),
              if (entry.secondaryLabel != null && entry.secondaryUrl != null)
                MicroMetaPill(
                  icon: Icons.folder_outlined,
                  label: entry.secondaryLabel!,
                  fg: palette.infoFg,
                  bg: palette.infoBg,
                  monospace: true,
                  onTap: () => _openUrl(entry.secondaryUrl!),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAppLogo(
    HubPalette palette, {
    required double size,
    required double radius,
  }) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Image.asset(
        'assets/app-logo.png',
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (context, error, stackTrace) => Container(
          width: size,
          height: size,
          color: palette.accentBg,
          child: Icon(
            Icons.smart_toy_rounded,
            size: size * 0.54,
            color: palette.accentFg,
          ),
        ),
      ),
    );
  }

  Widget _buildLicensesFooter(HubPalette palette) {
    return CompactCard(
      borderRadius: 16,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      onTap: () {
        showLicensePage(
          context: context,
          applicationName: FlavorConfig.appName,
          applicationVersion: _versionInfo.formattedVersion,
          applicationIcon: Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _buildAppLogo(palette, size: 56, radius: 14),
          ),
          applicationLegalese:
              'Open-source Android automation agent maintained by @nozelrosario.\n'
              'Independently evolved from orailnoor/private-agent.',
        );
      },
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: palette.surfaceInset,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: palette.borderSubtle),
            ),
            child: Icon(
              Icons.gavel_rounded,
              size: 18,
              color: palette.textSecondary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Open-Source Licenses',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: palette.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'View Flutter framework and third-party package licenses',
                  style: TextStyle(
                    fontSize: 12,
                    color: palette.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          Icon(
            Icons.chevron_right_rounded,
            color: palette.textSecondary,
          ),
        ],
      ),
    );
  }
}
