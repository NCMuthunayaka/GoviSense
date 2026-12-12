class FarmerProfile {
  const FarmerProfile({
    required this.farmerId,
    required this.name,
    required this.district,
    required this.division,
    required this.totalLandAcres,
    required this.primaryCrop,
    required this.lastSyncTime,
    this.soilPh,
    this.isRainfed,
    this.waterSource,
    this.waterReliability,
    this.plantingMonth,
    this.soilType,
    this.conditionsConfirmed = false,
  });

  final String farmerId;
  final String name;
  final String district;
  final String division;
  final double totalLandAcres;
  final String primaryCrop;
  final String lastSyncTime;
  final double? soilPh;
  final bool? isRainfed;
  final String? waterSource;
  final String? waterReliability;
  final int? plantingMonth;
  final String? soilType;
  final bool conditionsConfirmed;

  bool get setupComplete =>
      conditionsConfirmed &&
      district.isNotEmpty &&
      totalLandAcres > 0 &&
      waterSource != null &&
      waterReliability != null &&
      plantingMonth != null;

  double get landHectares => totalLandAcres * 0.404686;

  FarmerProfile copyWith({
    String? farmerId,
    String? name,
    String? district,
    String? division,
    double? totalLandAcres,
    String? primaryCrop,
    String? lastSyncTime,
    double? soilPh,
    bool? isRainfed,
    String? waterSource,
    String? waterReliability,
    int? plantingMonth,
    String? soilType,
    bool? conditionsConfirmed,
    bool clearSoilPh = false,
    bool clearSoilType = false,
  }) {
    return FarmerProfile(
      farmerId: farmerId ?? this.farmerId,
      name: name ?? this.name,
      district: district ?? this.district,
      division: division ?? this.division,
      totalLandAcres: totalLandAcres ?? this.totalLandAcres,
      primaryCrop: primaryCrop ?? this.primaryCrop,
      lastSyncTime: lastSyncTime ?? this.lastSyncTime,
      soilPh: clearSoilPh ? null : soilPh ?? this.soilPh,
      isRainfed: isRainfed ?? this.isRainfed,
      waterSource: waterSource ?? this.waterSource,
      waterReliability: waterReliability ?? this.waterReliability,
      plantingMonth: plantingMonth ?? this.plantingMonth,
      soilType: clearSoilType ? null : soilType ?? this.soilType,
      conditionsConfirmed: conditionsConfirmed ?? this.conditionsConfirmed,
    );
  }
}
