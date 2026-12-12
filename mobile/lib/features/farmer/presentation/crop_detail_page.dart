import '../../../core/localization/app_locale.dart';
import '../../../core/localization/localized_text.dart';

import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/localization/app_translations.dart';
import '../models/crop_item.dart';
import 'widgets/mini_gauge_widget.dart';
import 'widgets/water_drops_widget.dart';
import 'widgets/crop_image.dart';

class CropDetailPage extends StatelessWidget {
  const CropDetailPage({
    super.key,
    required this.crop,
    required this.language,
    required this.onChooseToPlant,
  });

  final CropItem crop;
  final AppLanguage language;
  final VoidCallback onChooseToPlant;

  @override
  Widget build(BuildContext context) {
    final language = AppLocaleScope.of(context, fallback: this.language);
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          // Hero App Bar with Image
          SliverAppBar(
            expandedHeight: 240,
            pinned: true,
            flexibleSpace: FlexibleSpaceBar(
              background: Stack(
                fit: StackFit.expand,
                children: [
                  CropImage(url: crop.imageUrl, fit: BoxFit.cover),
                  Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          Colors.black.withValues(alpha: 0.6),
                          Colors.transparent,
                          Colors.black.withValues(alpha: 0.8),
                        ],
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                      ),
                    ),
                  ),
                  Positioned(
                    bottom: 16,
                    left: 20,
                    right: 20,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: AppTheme.primary,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: LocalizedText(
                            crop.localizedFitBadge(language),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        LocalizedText(
                          crop.localizedName(language),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 22,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        LocalizedText(
                          crop.scientificName,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Body Content
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                // 1. Profit Breakdown Card
                _buildCard(
                  title: 'PROJECTED RETURN BREAKDOWN',
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: _buildMetricTile(
                              label: 'Cultivation Cost',
                              value: crop.cultivationCostEn,
                              icon: Icons.payments_outlined,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _buildMetricTile(
                              label: 'Expected Yield',
                              value: crop.expectedYieldEn,
                              icon: Icons.scale_outlined,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: AppTheme.primaryTint,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: AppTheme.primary.withValues(alpha: 0.2),
                          ),
                        ),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          alignment: WrapAlignment.spaceBetween,
                          children: [
                            const LocalizedText(
                              'Net Return / Acre',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                                color: AppTheme.primary,
                              ),
                            ),
                            LocalizedText(
                              crop.localizedProfit(language),
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w900,
                                color: AppTheme.ink,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),

                // 2. Cultivation Calendar
                _buildCard(
                  title: 'CULTIVATION TIMELINE',
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            children: [
                              const Icon(
                                Icons.calendar_today_rounded,
                                size: 16,
                                color: AppTheme.primary,
                              ),
                              const SizedBox(width: 8),
                              LocalizedText(
                                crop.localizedPlantWindow(language),
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                          const LocalizedText(
                            '→',
                            style: TextStyle(color: AppTheme.neutral400),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.oversupplyTint,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: LocalizedText(
                              crop.localizedHarvestWindow(language),
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                                color: AppTheme.oversupply,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          const LocalizedText(
                            'Water Requirement: ',
                            style: TextStyle(fontSize: 12),
                          ),
                          WaterDropsWidget(count: crop.waterNeed),
                          const Spacer(),
                          LocalizedText(
                            '${crop.maturityDays} Days Cycle',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: AppTheme.neutral600,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),

                if (crop.hasPriceData && crop.harvestPriceForecast != null)
                  _buildCard(
                    title: 'HARVEST PRICE FORECAST',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (crop.forecastLabel.isNotEmpty)
                          LocalizedText(
                            crop.forecastLabel,
                            style: const TextStyle(fontSize: 11, color: AppTheme.oversupply, fontWeight: FontWeight.bold),
                          ),
                        LocalizedText(
                          '${crop.harvestPriceForecast!.month}: Rs ${crop.harvestPriceForecast!.p50.toStringAsFixed(1)} / kg wholesale (P10–P90 ${crop.harvestPriceForecast!.p10.toStringAsFixed(1)}–${crop.harvestPriceForecast!.p90.toStringAsFixed(1)})',
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: AppTheme.ink),
                        ),
                        if (crop.harvestPriceForecast!.retailP50 != null)
                          LocalizedText(
                            'Retail midpoint: Rs ${crop.harvestPriceForecast!.retailP50!.toStringAsFixed(1)} / kg',
                            style: const TextStyle(fontSize: 11, color: AppTheme.neutral600),
                          ),
                        if (crop.monthlyPriceForecasts.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          SizedBox(
                            height: 100,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: crop.monthlyPriceForecasts.map((point) {
                                final max = crop.monthlyPriceForecasts.map((p) => p.p90).fold<double>(1, (a, b) => a > b ? a : b);
                                final rangeHeight = (point.p90 / max * 72).clamp(4.0, 72.0).toDouble();
                                final medianHeight = (point.p50 / max * 72).clamp(3.0, rangeHeight).toDouble();
                                return Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 1),
                                    child: Column(
                                      mainAxisAlignment: MainAxisAlignment.end,
                                      children: [
                                        SizedBox(
                                          height: rangeHeight,
                                          child: Align(
                                            alignment: Alignment.bottomCenter,
                                            child: Container(
                                              height: medianHeight,
                                              decoration: const BoxDecoration(
                                                color: AppTheme.primary,
                                                borderRadius: BorderRadius.vertical(top: Radius.circular(3)),
                                              ),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(height: 3),
                                        Text(point.month.length >= 7 ? point.month.substring(5) : point.month, style: const TextStyle(fontSize: 8, color: AppTheme.neutral600)),
                                      ],
                                    ),
                                  ),
                                );
                              }).toList(),
                            ),
                          ),
                          const SizedBox(height: 4),
                          const LocalizedText('Monthly wholesale P10–P90 scenarios; not a coverage guarantee.', style: TextStyle(fontSize: 10, color: AppTheme.neutral600)),
                        ],
                      ],
                    ),
                  ),
                const SizedBox(height: 14),

                // 3. Market Supply Pressure (SPI)
                _buildCard(
                  title: 'HARVEST MARKET PRESSURE (SPI)',
                  child: Column(
                    children: [
                      if (crop.hasSpiData)
                        MiniGaugeWidget(score: crop.spiScore, risk: crop.risk)
                      else
                        const LocalizedText('Market forecast unavailable'),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: AppTheme.background,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: AppTheme.cardBorder),
                        ),
                        child: LocalizedText(
                          crop.localizedRiskText(language),
                          style: const TextStyle(
                            fontSize: 12,
                            height: 1.4,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),

                // 4. Agronomic Advice & ASC Field Tip
                _buildCard(
                  title: 'AGRONOMIC GUIDELINES',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(
                            Icons.tips_and_updates_rounded,
                            color: AppTheme.primary,
                            size: 20,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const LocalizedText(
                                  'Agrarian Service Center Field Tip',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                LocalizedText(
                                  crop.localizedFieldTip(language),
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: AppTheme.neutral600,
                                    height: 1.4,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),

                // 5. Model Provenance & Trust Details
                _buildCard(
                  title: 'DATA INTEGRITY & MODEL TRUST',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (crop.spiFormula.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text(
                            'SPI Formula: ${crop.spiFormula}',
                            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                          ),
                        ),
                      if (crop.demandBasis.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text(
                            'Demand Basis: ${crop.demandBasis}',
                            style: const TextStyle(fontSize: 11, color: AppTheme.neutral600),
                          ),
                        ),
                      Text(
                        'Source: ${crop.sourceNote.isNotEmpty ? crop.sourceNote : 'DOA / CBSL / HARTI'}',
                        style: const TextStyle(fontSize: 11, color: AppTheme.neutral600),
                      ),
                      if (crop.licence.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            'Licence: ${crop.licence}',
                            style: const TextStyle(fontSize: 11, color: AppTheme.neutral600),
                          ),
                        ),
                      if (crop.asOf.isNotEmpty || crop.modelVersion.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            'As of ${crop.asOf.isNotEmpty ? crop.asOf : 'current'} · Model ${crop.modelVersion} · Data ${crop.dataVersion}',
                            style: const TextStyle(fontSize: 10, color: AppTheme.neutral600),
                          ),
                        ),
                    ],
                  ),
                ),
              ]),
            ),
          ),
        ],
      ),

      // Bottom CTA Bar
      bottomNavigationBar: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border(top: BorderSide(color: AppTheme.cardBorder)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.06),
              blurRadius: 10,
              offset: const Offset(0, -4),
            ),
          ],
        ),
        child: SafeArea(
          child: ElevatedButton.icon(
            onPressed: onChooseToPlant,
            icon: const Icon(Icons.check_circle_rounded),
            label: LocalizedText(
              'Declare & Record Planting (${crop.localizedName(language)})',
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCard({required String title, required Widget child}) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppTheme.cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LocalizedText(
            title,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.bold,
              color: AppTheme.neutral600,
              letterSpacing: 0.8,
            ),
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }

  Widget _buildMetricTile({
    required String label,
    required String value,
    required IconData icon,
  }) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppTheme.background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 14, color: AppTheme.neutral600),
              const SizedBox(width: 4),
              Expanded(
                child: LocalizedText(
                  label,
                  style: const TextStyle(
                    fontSize: 10,
                    color: AppTheme.neutral600,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          LocalizedText(
            value,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: AppTheme.ink,
            ),
          ),
        ],
      ),
    );
  }
}
