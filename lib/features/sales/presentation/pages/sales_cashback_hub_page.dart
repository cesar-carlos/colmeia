import 'dart:async';

import 'package:colmeia/app/router/app_navigation.dart';
import 'package:colmeia/app/router/app_routes.dart';
import 'package:colmeia/core/layout/app_responsive_spacing.dart';
import 'package:colmeia/features/agent_queries/presentation/agent_query_failure_presentation.dart';
import 'package:colmeia/features/auth/presentation/controllers/auth_controller.dart';
import 'package:colmeia/features/sales/presentation/controllers/sales_cashback_controller.dart';
import 'package:colmeia/features/sales/presentation/widgets/sales_cashback_filters.dart';
import 'package:colmeia/features/sales/presentation/widgets/sales_cashback_loading.dart';
import 'package:colmeia/features/sales/presentation/widgets/sales_cashback_results.dart';
import 'package:colmeia/l10n/app_localizations.dart';
import 'package:colmeia/shared/design_system/app_theme_tokens.dart';
import 'package:colmeia/shared/widgets/app_inline_error_panel.dart';
import 'package:colmeia/shared/widgets/app_section_card_with_heading.dart';
import 'package:colmeia/shared/widgets/navigation/app_shell_page_intro.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

class SalesCashbackHubPage extends StatefulWidget {
  const SalesCashbackHubPage({super.key});
  @override
  State<SalesCashbackHubPage> createState() => _SalesCashbackHubPageState();
}

class _SalesCashbackHubPageState extends State<SalesCashbackHubPage> {
  String? _user;
  bool _bound = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final user = context.watch<AuthController>().session?.userId;
    if (_bound && _user == user) return;
    _user = user;
    _bound = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _user == user) {
        unawaited(context.read<SalesCashbackController>().bindUser(user));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.watch<SalesCashbackController>();
    final t = context.appTokens;
    if (c.boundUserId != _user) {
      return Padding(
        padding: context.pageScrollPadding(t),
        child: const SalesCashbackLoading(),
      );
    }
    final error = c.failure == null
        ? null
        : AgentQueryFailurePresentation.from(c.failure!, l);
    return SingleChildScrollView(
      padding: context.pageScrollPadding(t),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppShellPageIntro(
            title: l.cashbackHubTitle,
            subtitle: l.cashbackHubSubtitle,
            sectionLabel: l.shellNavSalesLabel,
            onSectionLabelTap: () => context.goTo(AppRoute.sales),
          ),
          SizedBox(height: t.sectionSpacing),
          SalesCashbackFilters(
            key: ValueKey('${c.agentId}/${c.branch}/${c.indicator.name}'),
            controller: c,
          ),
          SizedBox(height: t.gapMd),
          if (c.loading && c.metadata == null) const SalesCashbackLoading(),
          if (error != null && !error.suppressPanel)
            AppInlineErrorPanel(
              title: error.title,
              message: error.message,
              tone: error.panelTone,
              retryLabel: l.cashbackUiApply,
              onRetry: error.showRetry ? () => unawaited(c.retry()) : null,
            ),
          if ((!c.loading || c.metadata != null) && error == null) ...[
            if (c.branch == null)
              Text(l.cashbackUiChoose)
            else
              SalesCashbackResults(controller: c),
          ],
          SizedBox(height: t.sectionSpacing),
          Text(l.cashbackUiLimits),
          SizedBox(height: t.gapMd),
          AppSectionCardWithHeading(
            title: l.cashbackEstimateSectionTitle,
            child: Text(l.cashbackEstimateSectionDescription),
          ),
        ],
      ),
    );
  }
}
