import 'dart:async';

import 'package:colmeia/core/formatters/app_br_formatters.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_catalog.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_filters.dart';
import 'package:colmeia/features/agent_queries/presentation/agent_query_failure_presentation.dart';
import 'package:colmeia/features/sales/presentation/controllers/sales_cashback_controller.dart';
import 'package:colmeia/features/sales/presentation/localization/sales_cashback_l10n.dart';
import 'package:colmeia/features/sales/presentation/widgets/sales_card_filter_trigger.dart';
import 'package:colmeia/features/sales/presentation/widgets/sales_filters_sheet_scaffold.dart';
import 'package:colmeia/features/sales/presentation/widgets/sales_single_agent_picker_control.dart';
import 'package:colmeia/l10n/app_localizations.dart';
import 'package:colmeia/shared/design_system/app_theme_tokens.dart';
import 'package:colmeia/shared/filters/dashboard_filter.dart';
import 'package:colmeia/shared/widgets/app_inline_error_panel.dart';
import 'package:colmeia/shared/widgets/forms/app_dropdown_field.dart';
import 'package:colmeia/shared/widgets/forms/app_form_builder_date_picker_field.dart';
import 'package:colmeia/shared/widgets/forms/app_form_builder_dropdown_field.dart';
import 'package:colmeia/shared/widgets/forms/app_form_builder_text_field.dart';
import 'package:flutter_form_builder/flutter_form_builder.dart';
import 'package:material_ui/material_ui.dart';

class SalesCashbackFilters extends StatelessWidget {
  const SalesCashbackFilters({required this.controller, super.key});
  final SalesCashbackController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final l = AppLocalizations.of(context);
    final agents = c.agents.where((a) => a.agentId == c.agentId);
    return SalesCardFilterTrigger(
      enabled: !c.loading,
      buttonSemanticsLabel: l.reportFiltersButton,
      onTap: () => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: false,
        builder: (_) => _CashbackFiltersSheet(controller: c),
      ),
      summaryItems: [
        SalesCardFilterSummaryItem(
          label: l.salesBranchFilterLabel,
          value: agents.isEmpty
              ? l.salesBranchPickerEmpty
              : agents.first.displayName,
        ),
        SalesCardFilterSummaryItem(
          label: l.cashbackUiReport,
          value: cashbackIndicatorLabel(c.indicator, l),
        ),
        if (c.historical)
          SalesCardFilterSummaryItem(
            label: l.cashbackUiPeriod,
            value:
                '${AppBrFormatters.shortDateFormat.format(c.start)} – ${AppBrFormatters.shortDateFormat.format(c.end)}',
          ),
        if (c.indicator == CashbackIndicator.balance ||
            c.indicator == CashbackIndicator.customers ||
            c.indicator == CashbackIndicator.cohort)
          SalesCardFilterSummaryItem(
            label: c.indicator == CashbackIndicator.cohort
                ? l.cashbackUiObservation
                : l.cashbackUiDays,
            value: '${c.days}',
          ),
        if (c.indicator == CashbackIndicator.customers) ...[
          if (c.search.isNotEmpty)
            SalesCardFilterSummaryItem(
              label: l.cashbackUiSearch,
              value: c.search,
            ),
          SalesCardFilterSummaryItem(
            label: l.cashbackUiMobile,
            value: switch (c.mobile) {
              CashbackMobileFilter.all => l.cashbackUiAll,
              CashbackMobileFilter.present => l.cashbackUiYes,
              CashbackMobileFilter.absent => l.cashbackUiNo,
            },
          ),
        ],
      ],
    );
  }
}

class _CashbackFiltersSheet extends StatefulWidget {
  const _CashbackFiltersSheet({required this.controller});
  final SalesCashbackController controller;
  @override
  State<_CashbackFiltersSheet> createState() => _SalesCashbackFiltersState();
}

class _SalesCashbackFiltersState extends State<_CashbackFiltersSheet> {
  GlobalKey<FormBuilderState> _form = GlobalKey<FormBuilderState>();
  late final SalesCashbackController _draft;

  @override
  void initState() {
    super.initState();
    _draft = widget.controller.createFilterDraft()..addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _draft.removeListener(_changed);
    _draft.dispose();
    super.dispose();
  }

  void _saveFields() {
    _form.currentState?.save();
    final values = _form.currentState?.value ?? {};
    final range = values['period'] as DateTimeRange?;
    _draft.start = range?.start ?? _draft.start;
    _draft.end = range?.end ?? _draft.end;
    _draft.days = int.tryParse(values['days'] as String? ?? '') ?? _draft.days;
    _draft.search = (values['search'] as String? ?? _draft.search).trim();
    _draft.mobile = values['mobile'] as CashbackMobileFilter? ?? _draft.mobile;
  }

  void _apply() {
    if (!(_form.currentState?.saveAndValidate() ?? false)) return;
    _saveFields();
    unawaited(widget.controller.applyFilterDraft(_draft));
    Navigator.of(context).pop();
  }

  void _clear() {
    final today = DateTime.now();
    setState(() {
      _draft.start = DateTime(today.year, today.month, today.day - 29);
      _draft.end = DateTime(today.year, today.month, today.day);
      _draft.days = 7;
      _draft.search = '';
      _draft.mobile = CashbackMobileFilter.all;
      _form = GlobalKey<FormBuilderState>();
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = _draft;
    final l = AppLocalizations.of(context);
    final gap = SizedBox(height: context.appTokens.gapMd);
    final window =
        c.indicator == CashbackIndicator.balance ||
        c.indicator == CashbackIndicator.customers ||
        c.indicator == CashbackIndicator.cohort;
    final error = c.failure == null
        ? null
        : AgentQueryFailurePresentation.from(c.failure!, l);
    return SalesFiltersSheetScaffold(
      title: l.reportFiltersTitleWithContext(l.cashbackHubTitle),
      primaryActionLabel: l.reportFiltersApplyAction,
      secondaryActionLabel: l.reportFiltersClearAction,
      onPrimaryAction: _apply,
      onSecondaryAction: _clear,
      canPrimaryAction: !c.loading && c.branch != null && c.boundUserId != null,
      bodyBuilder: (scrollController) => ListView(
        controller: scrollController,
        padding: EdgeInsets.all(context.appTokens.contentSpacing),
        children: [
          if (c.loading) const LinearProgressIndicator(),
          if (error != null && !error.suppressPanel)
            AppInlineErrorPanel(
              title: error.title,
              message: error.message,
              tone: error.panelTone,
              retryLabel: l.cashbackUiApply,
              onRetry: error.showRetry ? () => unawaited(c.retry()) : null,
            ),
          SalesFiltersSectionHeader(
            title: l.salesBranchFilterLabel,
            subtitle: l.salesBranchRequiredMessage,
            requiredBadgeLabel: l.reportFiltersRequiredCount(1),
          ),
          gap,
          SalesBranchPickerControl(
            l10n: l,
            availableBranches: [
              for (final agent in c.agents)
                DashboardAgentOption(
                  agentId: agent.agentId,
                  name: agent.displayName,
                  connectionStatus: agent.connectionStatus,
                  missingLocalClientToken: !agent.hasClientToken,
                ),
            ],
            selectedBranchId: c.agentId,
            enabled: !c.loading,
            showTrailingFilterButton: false,
            onSelectionChanged: (id) => unawaited(c.selectAgent(id)),
          ),
          gap,
          AppDropdownField<CashbackIndicator>(
            label: l.cashbackUiReport,
            value: c.indicator,
            enabled: !c.loading,
            options: [
              for (final i in SalesCashbackController.supported)
                AppDropdownOption(
                  value: i,
                  label: cashbackIndicatorLabel(i, l),
                ),
            ],
            onChanged: (v) {
              if (v != null) {
                _saveFields();
                _form = GlobalKey<FormBuilderState>();
                unawaited(c.selectIndicator(v));
              }
            },
          ),
          gap,
          FormBuilder(
            key: _form,
            enabled: !c.loading,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (c.historical) ...[
                  AppFormBuilderDateRangePickerField(
                    name: 'period',
                    label: l.cashbackUiPeriod,
                    initialValue: DateTimeRange(start: c.start, end: c.end),
                    validator: (v) => v == null ? l.cashbackUiInvalid : null,
                  ),
                  gap,
                ],
                if (window) ...[
                  AppFormBuilderTextField(
                    name: 'days',
                    label: c.indicator == CashbackIndicator.cohort
                        ? l.cashbackUiObservation
                        : l.cashbackUiDays,
                    initialValue: '${c.days}',
                    keyboardType: TextInputType.number,
                    validator: (v) {
                      final n = int.tryParse(v ?? '');
                      return n == null || n < 1 || n > 365
                          ? l.cashbackUiInvalid
                          : null;
                    },
                  ),
                  gap,
                ],
                if (c.indicator == CashbackIndicator.customers) ...[
                  AppFormBuilderTextField(
                    name: 'search',
                    label: l.cashbackUiSearch,
                    initialValue: c.search,
                    validator: (v) =>
                        (v?.length ?? 0) > 200 ? l.cashbackUiInvalid : null,
                  ),
                  gap,
                  AppFormBuilderDropdownField<CashbackMobileFilter>(
                    name: 'mobile',
                    label: l.cashbackUiMobile,
                    initialValue: c.mobile,
                    options: [
                      AppDropdownOption(
                        value: CashbackMobileFilter.all,
                        label: l.cashbackUiAll,
                      ),
                      AppDropdownOption(
                        value: CashbackMobileFilter.present,
                        label: l.cashbackUiYes,
                      ),
                      AppDropdownOption(
                        value: CashbackMobileFilter.absent,
                        label: l.cashbackUiNo,
                      ),
                    ],
                  ),
                  gap,
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
