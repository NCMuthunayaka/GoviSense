class HarvestReport {
  const HarvestReport({
    required this.clientId,
    required this.plantingReportId,
    required this.pseudonymousId,
    required this.cropId,
    required this.season,
    required this.areaHarvestedHa,
    required this.harvestQuantityKg,
    this.lossKg = 0.0,
    this.quantitySoldKg = 0.0,
    this.quantityStoredKg = 0.0,
    this.salePriceRsKg,
    this.saleChannel,
    this.harvestDate,
    this.notes,
    this.harvestId,
    this.yieldMtPerHa,
    this.flags = const [],
    this.syncState = 'saved_locally',
    this.lastError,
    this.retryCount = 0,
    this.createdAt,
  });

  final String clientId;
  final String plantingReportId;
  final String pseudonymousId;
  final String cropId;
  final String season;
  final double areaHarvestedHa;
  final double harvestQuantityKg;
  final double lossKg;
  final double quantitySoldKg;
  final double quantityStoredKg;
  final double? salePriceRsKg;
  final String? saleChannel;
  final String? harvestDate;
  final String? notes;
  final String? harvestId;
  final double? yieldMtPerHa;
  final List<String> flags;
  final String syncState; // 'saved_locally' | 'sending' | 'verified' | 'failed'
  final String? lastError;
  final int retryCount;
  final String? createdAt;

  bool get isVerified => syncState == 'verified' && (harvestId?.isNotEmpty ?? false);

  HarvestReport copyWith({
    String? harvestId,
    double? yieldMtPerHa,
    List<String>? flags,
    String? syncState,
    String? lastError,
    bool clearError = false,
    int? retryCount,
  }) {
    return HarvestReport(
      clientId: clientId,
      plantingReportId: plantingReportId,
      pseudonymousId: pseudonymousId,
      cropId: cropId,
      season: season,
      areaHarvestedHa: areaHarvestedHa,
      harvestQuantityKg: harvestQuantityKg,
      lossKg: lossKg,
      quantitySoldKg: quantitySoldKg,
      quantityStoredKg: quantityStoredKg,
      salePriceRsKg: salePriceRsKg,
      saleChannel: saleChannel,
      harvestDate: harvestDate,
      notes: notes,
      harvestId: harvestId ?? this.harvestId,
      yieldMtPerHa: yieldMtPerHa ?? this.yieldMtPerHa,
      flags: flags ?? this.flags,
      syncState: syncState ?? this.syncState,
      lastError: clearError ? null : (lastError ?? this.lastError),
      retryCount: retryCount ?? this.retryCount,
      createdAt: createdAt,
    );
  }

  Map<String, dynamic> toApiPayload() => {
    'planting_report_id': plantingReportId,
    'pseudonymous_id': pseudonymousId,
    'crop_id': cropId.replaceFirst('crop-', ''),
    'season': season,
    'area_harvested_ha': double.parse(areaHarvestedHa.toStringAsFixed(2)),
    'harvest_quantity_kg': harvestQuantityKg,
    'loss_kg': lossKg,
    'quantity_sold_kg': quantitySoldKg,
    'quantity_stored_kg': quantityStoredKg,
    if (harvestDate != null && harvestDate!.isNotEmpty) 'harvest_date': harvestDate,
    if (salePriceRsKg != null) 'sale_price_rs_kg': salePriceRsKg,
    if (saleChannel != null && saleChannel!.isNotEmpty) 'sale_channel': saleChannel,
    if (notes != null && notes!.isNotEmpty) 'notes': notes,
  };

  Map<String, dynamic> toJson() => {
    'client_id': clientId,
    'planting_report_id': plantingReportId,
    'pseudonymous_id': pseudonymousId,
    'crop_id': cropId,
    'season': season,
    'area_harvested_ha': areaHarvestedHa,
    'harvest_quantity_kg': harvestQuantityKg,
    'loss_kg': lossKg,
    'quantity_sold_kg': quantitySoldKg,
    'quantity_stored_kg': quantityStoredKg,
    'sale_price_rs_kg': salePriceRsKg,
    'sale_channel': saleChannel,
    'harvest_date': harvestDate,
    'notes': notes,
    'harvest_id': harvestId,
    'yield_mt_per_ha': yieldMtPerHa,
    'flags': flags,
    'sync_state': syncState,
    'last_error': lastError,
    'retry_count': retryCount,
    'created_at': createdAt,
  };

  factory HarvestReport.fromJson(Map<String, dynamic> json) {
    final hid = json['harvest_id']?.toString();
    return HarvestReport(
      clientId: json['client_id']?.toString() ?? hid ?? 'HVST-LOCAL',
      plantingReportId: json['planting_report_id']?.toString() ?? '',
      pseudonymousId: json['pseudonymous_id']?.toString() ?? '',
      cropId: json['crop_id']?.toString() ?? '',
      season: json['season']?.toString() ?? '',
      areaHarvestedHa: (json['area_harvested_ha'] as num?)?.toDouble() ?? 0.0,
      harvestQuantityKg: (json['harvest_quantity_kg'] as num?)?.toDouble() ?? 0.0,
      lossKg: (json['loss_kg'] as num?)?.toDouble() ?? 0.0,
      quantitySoldKg: (json['quantity_sold_kg'] as num?)?.toDouble() ?? 0.0,
      quantityStoredKg: (json['quantity_stored_kg'] as num?)?.toDouble() ?? 0.0,
      salePriceRsKg: (json['sale_price_rs_kg'] as num?)?.toDouble(),
      saleChannel: (json['sale_channel'] ?? json['channel_code'])?.toString(),
      harvestDate: json['harvest_date']?.toString(),
      notes: json['notes']?.toString(),
      harvestId: hid,
      yieldMtPerHa: (json['yield_mt_per_ha'] as num?)?.toDouble(),
      flags: (json['flags'] as List?)?.map((e) => e.toString()).toList() ?? const [],
      syncState: json['sync_state']?.toString() ?? ((hid != null && hid.isNotEmpty) ? 'verified' : 'saved_locally'),
      lastError: json['last_error']?.toString(),
      retryCount: (json['retry_count'] as num?)?.toInt() ?? 0,
      createdAt: (json['created_at'] ?? json['submitted_at'])?.toString(),
    );
  }
}

