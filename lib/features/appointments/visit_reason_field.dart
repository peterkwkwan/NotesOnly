import 'package:flutter/material.dart';

import '../../data/database.dart';
import '../../data/database_provider.dart';
import '../../data/visit_reason_prices.dart';
import '../../theme/theme.dart';

/// Optional visit reason. Suggestions come from the clinic list. Empty is allowed.
class VisitReasonField extends StatefulWidget {
  const VisitReasonField({
    super.key,
    required this.controller,
    required this.suggestions,
    this.enabled = true,
    this.style,
    this.decoration,
  });

  final TextEditingController controller;
  final List<String> suggestions;
  final bool enabled;
  final TextStyle? style;
  final InputDecoration? decoration;

  @override
  State<VisitReasonField> createState() => _VisitReasonFieldState();
}

class _VisitReasonFieldState extends State<VisitReasonField> {
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RawAutocomplete<String>(
      textEditingController: widget.controller,
      focusNode: _focus,
      optionsBuilder: (value) {
        if (!widget.enabled) return const Iterable<String>.empty();
        final names = widget.suggestions;
        final q = value.text.trim().toLowerCase();
        if (q.isEmpty) return names;
        return names.where((p) => p.toLowerCase().contains(q));
      },
      optionsViewBuilder: _visitReasonOptions,
      fieldViewBuilder: (context, controller, focusNode, onSubmitted) {
        return TextField(
          controller: controller,
          focusNode: focusNode,
          enabled: widget.enabled,
          style: widget.style,
          decoration: widget.decoration,
          onSubmitted: (_) => onSubmitted(),
        );
      },
    );
  }
}

/// Clinic suggestions plus the resolved amount. The amount is not saved.
class VisitReasonInput extends StatelessWidget {
  const VisitReasonInput({
    super.key,
    required this.controller,
    required this.minutes,
    required this.practitionerUid,
    this.enabled = true,
    this.style,
    this.decoration,
  });

  final TextEditingController controller;
  final int minutes;
  final String practitionerUid;
  final bool enabled;
  final TextStyle? style;
  final InputDecoration? decoration;

  @override
  Widget build(BuildContext context) {
    final db = AppDatabaseProvider.of(context);
    return StreamBuilder<String?>(
      stream: db.watchSetting(AppDatabase.visitReasonTemplatesKey),
      builder: (context, snap) {
        final catalog = parseVisitReasonCatalog(snap.data);
        return ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final amount = resolveVisitReasonPrice(
              catalog,
              reason: controller.text,
              minutes: minutes,
              practitionerUid: practitionerUid,
            );
            final c = PelviColors.of(context);
            final base = decoration ?? const InputDecoration();
            return VisitReasonField(
              controller: controller,
              suggestions: catalog.names,
              enabled: enabled,
              style: style,
              decoration: amount == null
                  ? base
                  : base.copyWith(
                      suffix: Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: Text(
                          '$amount ${catalog.currency}',
                          style: TextStyle(
                            fontSize: 13,
                            color: c.inkMuted,
                          ),
                        ),
                      ),
                    ),
            );
          },
        );
      },
    );
  }
}

/// Same border treatment as the desktop appointment-notes field.
InputDecoration desktopVisitReasonDecoration(PelviPalette c) {
  return InputDecoration(
    hintText: 'Visit reason',
    hintStyle: TextStyle(fontSize: 13, color: c.inkMuted),
    filled: true,
    fillColor: c.surface,
    contentPadding: const EdgeInsets.all(12),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(PelviRadius.sm),
      borderSide: BorderSide(color: c.border),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(PelviRadius.sm),
      borderSide: BorderSide(color: c.border),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(PelviRadius.sm),
      borderSide: BorderSide(color: c.pink700),
    ),
    disabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(PelviRadius.sm),
      borderSide: BorderSide(color: c.border),
    ),
  );
}

Widget _visitReasonOptions(
  BuildContext context,
  AutocompleteOnSelected<String> onSelected,
  Iterable<String> options,
) {
  final c = PelviColors.of(context);
  return Align(
    alignment: Alignment.topLeft,
    child: Material(
      color: c.surface,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: c.border),
        borderRadius: BorderRadius.circular(PelviRadius.sm),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 200),
        child: ListView.builder(
          padding: EdgeInsets.zero,
          shrinkWrap: true,
          itemCount: options.length,
          itemBuilder: (context, index) {
            final option = options.elementAt(index);
            final highlight =
                AutocompleteHighlightedOption.of(context) == index;
            return InkWell(
              onTap: () => onSelected(option),
              child: Container(
                color: highlight ? c.pink50 : c.surface,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Text(
                  option,
                  style: TextStyle(fontSize: 13, color: c.ink),
                ),
              ),
            );
          },
        ),
      ),
    ),
  );
}
