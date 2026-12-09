import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Contrast-verified light & dark color tokens for the Personas, Skills & Routines Hub
/// and its visual editors.
class HubPalette {
  final bool isDark;
  final Color surfaceCard;
  final Color surfaceInset;
  final Color surfaceHeader;
  final Color borderSubtle;
  final Color borderActive;
  final Color textPrimary;
  final Color textSecondary;
  final Color accentFg;
  final Color accentBg;
  final Color filledPrimaryBg;
  final Color filledPrimaryFg;
  final Color warningFg;
  final Color warningBg;
  final Color successFg;
  final Color successBg;
  final Color tealFg;
  final Color tealBg;
  final Color infoFg;
  final Color infoBg;
  final Color dangerFg;
  final Color dangerBg;
  final Color neutralChipBg;

  const HubPalette._({
    required this.isDark,
    required this.surfaceCard,
    required this.surfaceInset,
    required this.surfaceHeader,
    required this.borderSubtle,
    required this.borderActive,
    required this.textPrimary,
    required this.textSecondary,
    required this.accentFg,
    required this.accentBg,
    required this.filledPrimaryBg,
    required this.filledPrimaryFg,
    required this.warningFg,
    required this.warningBg,
    required this.successFg,
    required this.successBg,
    required this.tealFg,
    required this.tealBg,
    required this.infoFg,
    required this.infoBg,
    required this.dangerFg,
    required this.dangerBg,
    required this.neutralChipBg,
  });

  factory HubPalette.of(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    if (isDark) {
      return HubPalette._(
        isDark: true,
        surfaceCard: const Color(0xFF151D30),
        surfaceInset: const Color(0xFF1E293B),
        surfaceHeader: const Color(0xFF111827),
        borderSubtle: const Color(0xFF2D3B56),
        borderActive: const Color(0xFF818CF8),
        textPrimary: const Color(0xFFF8FAFC),
        textSecondary: const Color(0xFF94A3B8),
        accentFg: const Color(0xFFA5B4FC),
        accentBg: const Color(0xFF6366F1).withValues(alpha: 0.22),
        filledPrimaryBg: const Color(0xFF6366F1),
        filledPrimaryFg: Colors.white,
        warningFg: const Color(0xFFFCD34D),
        warningBg: const Color(0xFFF59E0B).withValues(alpha: 0.16),
        successFg: const Color(0xFF4ADE80),
        successBg: const Color(0xFF22C55E).withValues(alpha: 0.16),
        tealFg: const Color(0xFF5EEAD4),
        tealBg: const Color(0xFF14B8A6).withValues(alpha: 0.16),
        infoFg: const Color(0xFF7DD3FC),
        infoBg: const Color(0xFF38BDF8).withValues(alpha: 0.16),
        dangerFg: const Color(0xFFF87171),
        dangerBg: const Color(0xFFEF4444).withValues(alpha: 0.16),
        neutralChipBg: const Color(0xFF1E293B),
      );
    }
    return HubPalette._(
      isDark: false,
      surfaceCard: const Color(0xFFFFFFFF),
      surfaceInset: const Color(0xFFF8FAFC),
      surfaceHeader: const Color(0xFFF1F5F9),
      borderSubtle: const Color(0xFFE2E8F0),
      borderActive: const Color(0xFF4F46E5),
      textPrimary: const Color(0xFF0F172A),
      textSecondary: const Color(0xFF475569),
      accentFg: const Color(0xFF4F46E5),
      accentBg: const Color(0xFF4F46E5).withValues(alpha: 0.10),
      filledPrimaryBg: const Color(0xFF4F46E5),
      filledPrimaryFg: Colors.white,
      warningFg: const Color(0xFFB45309),
      warningBg: const Color(0xFFF59E0B).withValues(alpha: 0.12),
      successFg: const Color(0xFF15803D),
      successBg: const Color(0xFF16A34A).withValues(alpha: 0.10),
      tealFg: const Color(0xFF0F766E),
      tealBg: const Color(0xFF0D9488).withValues(alpha: 0.10),
      infoFg: const Color(0xFF0369A1),
      infoBg: const Color(0xFF0284C7).withValues(alpha: 0.10),
      dangerFg: const Color(0xFFDC2626),
      dangerBg: const Color(0xFFDC2626).withValues(alpha: 0.10),
      neutralChipBg: const Color(0xFFF1F5F9),
    );
  }

  /// Compact, high-contrast input decoration for forms and search bars.
  InputDecoration inputDecoration({
    String? labelText,
    String? hintText,
    String? helperText,
    String? errorText,
    Widget? prefixIcon,
    Widget? suffixIcon,
    EdgeInsetsGeometry contentPadding = const EdgeInsets.symmetric(
      horizontal: 12,
      vertical: 10,
    ),
  }) {
    return InputDecoration(
      isDense: true,
      filled: true,
      fillColor: surfaceInset,
      labelText: labelText,
      hintText: hintText,
      helperText: helperText,
      errorText: errorText,
      prefixIcon: prefixIcon,
      suffixIcon: suffixIcon,
      labelStyle: TextStyle(fontSize: 13, color: textSecondary),
      hintStyle: TextStyle(
        fontSize: 12.5,
        color: textSecondary.withValues(alpha: 0.78),
      ),
      helperStyle: TextStyle(fontSize: 11, color: textSecondary),
      contentPadding: contentPadding,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: borderSubtle),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: borderSubtle),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: borderActive, width: 1.5),
      ),
    );
  }
}

/// Responsive breakpoints and modal helpers shared across phones and tablets.
class HubLayout {
  HubLayout._();

  static const double tabletBreakpoint = 600;
  static const double twoPaneBreakpoint = 720;
  static const double wideTabletBreakpoint = 840;

  static bool isTablet(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= tabletBreakpoint;

  static bool isTwoPane(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= twoPaneBreakpoint;

  static bool isWideTablet(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= wideTabletBreakpoint;

  static int hubColumnsForWidth(double width) {
    if (width >= 1020) return 3;
    if (width >= tabletBreakpoint) return 2;
    return 1;
  }

  /// Presents a bottom sheet constrained cleanly on tablets so modals don't
  /// stretch across wide displays.
  static Future<T?> showAdaptiveSheet<T>(
    BuildContext context, {
    required WidgetBuilder builder,
    double maxWidth = 540,
  }) {
    final palette = HubPalette.of(context);
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: palette.surfaceCard,
      constraints: BoxConstraints(maxWidth: maxWidth),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: builder,
    );
  }

  /// Builds either a single-column sliver list (phones) or a responsive
  /// multi-column row grid (tablets) that adapts naturally to intrinsic heights.
  static Widget buildResponsiveGridSliver({
    required List<Widget> children,
    required int columns,
    double horizontalPadding = 12,
    double columnGap = 10,
    double rowGap = 8,
    double bottomPadding = 24,
    bool equalizeRowHeight = false,
  }) {
    if (columns <= 1) {
      return SliverPadding(
        padding: EdgeInsets.fromLTRB(
          horizontalPadding,
          4,
          horizontalPadding,
          bottomPadding,
        ),
        sliver: SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, index) => Padding(
              padding: EdgeInsets.only(bottom: rowGap),
              child: children[index],
            ),
            childCount: children.length,
          ),
        ),
      );
    }

    final rowCount = (children.length / columns).ceil();
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(
        horizontalPadding,
        4,
        horizontalPadding,
        bottomPadding,
      ),
      sliver: SliverList(
        delegate: SliverChildBuilderDelegate(
          (context, rowIndex) {
            final start = rowIndex * columns;
            final rowWidgets = <Widget>[];
            for (var c = 0; c < columns; c++) {
              final itemIndex = start + c;
              if (c > 0) {
                rowWidgets.add(SizedBox(width: columnGap));
              }
              if (itemIndex < children.length) {
                rowWidgets.add(Expanded(child: children[itemIndex]));
              } else {
                rowWidgets.add(const Expanded(child: SizedBox.shrink()));
              }
            }
            final row = Row(
              crossAxisAlignment: equalizeRowHeight
                  ? CrossAxisAlignment.stretch
                  : CrossAxisAlignment.start,
              children: rowWidgets,
            );
            return Padding(
              padding: EdgeInsets.only(bottom: rowGap),
              child: equalizeRowHeight ? IntrinsicHeight(child: row) : row,
            );
          },
          childCount: rowCount,
        ),
      ),
    );
  }
}

/// Compact bordered card with crisp outlines in both light and dark themes.
class CompactCard extends StatelessWidget {
  final Widget child;
  final bool isHighlighted;
  final Color? borderColor;
  final Color? backgroundColor;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry? padding;
  final double borderRadius;

  const CompactCard({
    super.key,
    required this.child,
    this.isHighlighted = false,
    this.borderColor,
    this.backgroundColor,
    this.onTap,
    this.padding,
    this.borderRadius = 14,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HubPalette.of(context);
    final resolvedBorder = borderColor ??
        (isHighlighted ? palette.borderActive : palette.borderSubtle);
    final borderWidth = isHighlighted ? 1.6 : 1.0;

    return Material(
      color: backgroundColor ?? palette.surfaceCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(borderRadius),
        side: BorderSide(color: resolvedBorder, width: borderWidth),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: padding != null ? Padding(padding: padding!, child: child) : child,
      ),
    );
  }
}

/// Compact collapsible (or always-open) section card used across editors.
class CompactSectionCard extends StatefulWidget {
  final String title;
  final IconData icon;
  final String? summary;
  final Widget? trailing;
  final Widget child;
  final bool collapsible;
  final bool initiallyExpanded;
  final bool expandOnWideTablet;
  final EdgeInsetsGeometry contentPadding;

  const CompactSectionCard({
    super.key,
    required this.title,
    required this.icon,
    required this.child,
    this.summary,
    this.trailing,
    this.collapsible = true,
    this.initiallyExpanded = true,
    this.expandOnWideTablet = false,
    this.contentPadding = const EdgeInsets.fromLTRB(12, 10, 12, 12),
  });

  @override
  State<CompactSectionCard> createState() => _CompactSectionCardState();
}

class _CompactSectionCardState extends State<CompactSectionCard> {
  late bool _expanded;
  bool _initialized = false;

  @override
  void initState() {
    super.initState();
    _expanded = widget.initiallyExpanded || !widget.collapsible;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      if (widget.expandOnWideTablet && HubLayout.isWideTablet(context)) {
        _expanded = true;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = HubPalette.of(context);

    return CompactCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: widget.collapsible
                ? () => setState(() => _expanded = !_expanded)
                : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  Icon(widget.icon, size: 18, color: palette.accentFg),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          widget.title,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: palette.textPrimary,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (widget.summary != null &&
                            widget.summary!.isNotEmpty)
                          Text(
                            widget.summary!,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: palette.textSecondary,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                      ],
                    ),
                  ),
                  if (widget.trailing != null) ...[
                    const SizedBox(width: 6),
                    widget.trailing!,
                  ],
                  if (widget.collapsible) ...[
                    const SizedBox(width: 4),
                    Icon(
                      _expanded
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      size: 20,
                      color: palette.textSecondary,
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (!widget.collapsible || _expanded) ...[
            Divider(height: 1, thickness: 1, color: palette.borderSubtle),
            Padding(
              padding: widget.contentPadding,
              child: widget.child,
            ),
          ],
        ],
      ),
    );
  }
}

/// High-contrast 11px metadata badge replacing tall Material Chips.
class MicroMetaPill extends StatelessWidget {
  final IconData? icon;
  final String label;
  final Color fg;
  final Color bg;
  final Color? borderColor;
  final VoidCallback? onTap;
  final bool monospace;

  const MicroMetaPill({
    super.key,
    this.icon,
    required this.label,
    required this.fg,
    required this.bg,
    this.borderColor,
    this.onTap,
    this.monospace = false,
  });

  @override
  Widget build(BuildContext context) {
    final pill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: borderColor ?? fg.withValues(alpha: 0.28),
          width: 0.9,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: fg),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                fontFamily: monospace ? 'monospace' : null,
                color: fg,
                height: 1.15,
              ),
            ),
          ),
        ],
      ),
    );

    if (onTap == null) return pill;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: pill,
    );
  }
}

/// Action descriptor for [CompactActionFooter].
class HubRowAction {
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool isHighlighted;
  final bool isDestructive;
  final bool isLoading;

  const HubRowAction({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.isHighlighted = false,
    this.isDestructive = false,
    this.isLoading = false,
  });
}

/// Overflow item descriptor for [CompactActionFooter].
class HubOverflowAction {
  final String value;
  final IconData icon;
  final String label;
  final bool isDestructive;
  final VoidCallback onSelected;

  const HubOverflowAction({
    required this.value,
    required this.icon,
    required this.label,
    required this.onSelected,
    this.isDestructive = false,
  });
}

/// Single-line aligned card footer with primary quick actions + overflow menu.
class CompactActionFooter extends StatelessWidget {
  final List<HubRowAction> actions;
  final List<HubOverflowAction> overflowActions;

  const CompactActionFooter({
    super.key,
    required this.actions,
    this.overflowActions = const [],
  });

  @override
  Widget build(BuildContext context) {
    final palette = HubPalette.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Divider(height: 1, thickness: 1, color: palette.borderSubtle),
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 2, 4, 2),
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: actions.map((act) {
                      final fg = act.isDestructive
                          ? palette.dangerFg
                          : (act.isHighlighted
                              ? palette.accentFg
                              : palette.textSecondary);
                      return TextButton.icon(
                        onPressed: act.onPressed,
                        style: TextButton.styleFrom(
                          foregroundColor: fg,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 6,
                          ),
                          minimumSize: const Size(0, 32),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        icon: act.isLoading
                            ? SizedBox(
                                width: 13,
                                height: 13,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: fg,
                                ),
                              )
                            : Icon(act.icon, size: 15, color: fg),
                        label: Text(
                          act.label,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: act.isHighlighted
                                ? FontWeight.w700
                                : FontWeight.w600,
                            color: fg,
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ),
              if (overflowActions.isNotEmpty)
                PopupMenuButton<String>(
                  icon: Icon(
                    Icons.more_horiz_rounded,
                    size: 18,
                    color: palette.textSecondary,
                  ),
                  tooltip: 'More actions',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                  onSelected: (val) {
                    for (final item in overflowActions) {
                      if (item.value == val) {
                        item.onSelected();
                        break;
                      }
                    }
                  },
                  itemBuilder: (ctx) => overflowActions
                      .map(
                        (item) => PopupMenuItem<String>(
                          value: item.value,
                          child: Row(
                            children: [
                              Icon(
                                item.icon,
                                size: 17,
                                color: item.isDestructive
                                    ? palette.dangerFg
                                    : palette.textPrimary,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                item.label,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: item.isDestructive
                                      ? palette.dangerFg
                                      : palette.textPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                      .toList(),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Compact numeric stepper tile for guardrails & numeric caps.
class CompactStepperField extends StatelessWidget {
  final String label;
  final int value;
  final int min;
  final int max;
  final int step;
  final int? longStep;
  final String suffix;
  final ValueChanged<int> onChanged;

  const CompactStepperField({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.step = 1,
    this.longStep,
    this.suffix = '',
  });

  @override
  Widget build(BuildContext context) {
    final palette = HubPalette.of(context);
    final clamped = value.clamp(min, max);
    final jump = longStep ?? (step * 5);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: palette.surfaceInset,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w500,
              color: palette.textSecondary,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              _stepBtn(
                palette: palette,
                icon: Icons.remove_rounded,
                enabled: clamped > min,
                onTap: () => onChanged((clamped - step).clamp(min, max)),
                onLongPress: () => onChanged((clamped - jump).clamp(min, max)),
              ),
              Expanded(
                child: InkWell(
                  onTap: () => _showDirectInputDialog(context, clamped),
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Text(
                      '$clamped$suffix',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: palette.textPrimary,
                        decoration: TextDecoration.underline,
                        decorationStyle: TextDecorationStyle.dotted,
                        decorationColor:
                            palette.textSecondary.withValues(alpha: 0.55),
                      ),
                    ),
                  ),
                ),
              ),
              _stepBtn(
                palette: palette,
                icon: Icons.add_rounded,
                enabled: clamped < max,
                onTap: () => onChanged((clamped + step).clamp(min, max)),
                onLongPress: () => onChanged((clamped + jump).clamp(min, max)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _showDirectInputDialog(
    BuildContext context,
    int currentValue,
  ) async {
    final typed = await showDialog<int>(
      context: context,
      builder: (_) => _StepperInputDialog(
        label: label,
        initialValue: currentValue,
        min: min,
        max: max,
        suffix: suffix,
      ),
    );
    if (typed != null) {
      onChanged(typed.clamp(min, max));
    }
  }

  Widget _stepBtn({
    required HubPalette palette,
    required IconData icon,
    required bool enabled,
    required VoidCallback onTap,
    VoidCallback? onLongPress,
  }) {
    return InkWell(
      onTap: enabled ? onTap : null,
      onLongPress: enabled ? onLongPress : null,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        width: 26,
        height: 26,
        decoration: BoxDecoration(
          color: enabled
              ? palette.accentBg
              : palette.borderSubtle.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Icon(
          icon,
          size: 16,
          color: enabled
              ? palette.accentFg
              : palette.textSecondary.withValues(alpha: 0.45),
        ),
      ),
    );
  }
}

class _StepperInputDialog extends StatefulWidget {
  final String label;
  final int initialValue;
  final int min;
  final int max;
  final String suffix;

  const _StepperInputDialog({
    required this.label,
    required this.initialValue,
    required this.min,
    required this.max,
    required this.suffix,
  });

  @override
  State<_StepperInputDialog> createState() => _StepperInputDialogState();
}

class _StepperInputDialogState extends State<_StepperInputDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue.toString());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final parsed = int.tryParse(_controller.text.trim());
    Navigator.pop(
      context,
      parsed != null ? parsed.clamp(widget.min, widget.max) : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final trimmedSuffix = widget.suffix.trim();
    return AlertDialog(
      title: Text('Set ${widget.label}'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        decoration: InputDecoration(
          labelText: 'Value (${widget.min}–${widget.max}${widget.suffix})',
          suffixText: trimmedSuffix.isEmpty ? null : trimmedSuffix,
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('Apply'),
        ),
      ],
    );
  }
}

/// Responsive editor body: 1 column on phones (< 720dp), centered 2 columns on tablets.
class ResponsiveTwoColumnEditor extends StatelessWidget {
  final List<Widget> leftChildren;
  final List<Widget> rightChildren;
  final double maxWidth;

  const ResponsiveTwoColumnEditor({
    super.key,
    required this.leftChildren,
    required this.rightChildren,
    this.maxWidth = 1120,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isTwoPane = constraints.maxWidth >= HubLayout.twoPaneBreakpoint;
        if (!isTwoPane) {
          final combined = [...leftChildren, ...rightChildren];
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: _withSpacing(combined, 10),
            ),
          );
        }

        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: _withSpacing(leftChildren, 12),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: _withSpacing(rightChildren, 12),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  List<Widget> _withSpacing(List<Widget> items, double gap) {
    final result = <Widget>[];
    for (var i = 0; i < items.length; i++) {
      if (i > 0) result.add(SizedBox(height: gap));
      result.add(items[i]);
    }
    return result;
  }
}

/// Primary AppBar action pill (`Save` or `+ New`) with crisp contrast in light & dark modes.
class AppBarActionPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final String? tooltip;

  const AppBarActionPill({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HubPalette.of(context);
    final btn = Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: FilledButton.icon(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: palette.filledPrimaryBg,
          foregroundColor: palette.filledPrimaryFg,
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 0),
          minimumSize: const Size(0, 32),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
        ),
        icon: Icon(icon, size: 16),
        label: Text(
          label,
          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
        ),
      ),
    );
    if (tooltip == null) return btn;
    return Tooltip(message: tooltip!, child: btn);
  }
}
