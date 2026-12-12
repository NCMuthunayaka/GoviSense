import 'package:flutter/material.dart';

import '../../data/farmer_repository.dart';

/// Explicit farmer input. Unknown measurements are never replaced by defaults.
class FarmSetupForm extends StatefulWidget {
  const FarmSetupForm({super.key, required this.repository});
  final FarmerRepository repository;

  @override
  State<FarmSetupForm> createState() => _FarmSetupFormState();
}

class _FarmSetupFormState extends State<FarmSetupForm> {
  final _form = GlobalKey<FormState>();
  final _land = TextEditingController();
  final _ph = TextEditingController();
  String? _district, _water, _reliability, _soil;
  int? _month;
  bool _unknownPh = false, _confirmed = false, _saving = false;
  bool _dirty = false;

  @override
  void initState() {
    super.initState();
    _load();
    widget.repository.addListener(_profileUpdated);
  }

  void _load() {
    final p = widget.repository.profile;
    _district = p.district.isEmpty ? null : p.district;
    _land.text = p.totalLandAcres > 0 ? p.totalLandAcres.toString() : '';
    // Legacy defaults must be explicitly entered again, not pre-confirmed.
    _ph.text = p.conditionsConfirmed ? p.soilPh?.toString() ?? '' : '';
    _unknownPh = p.conditionsConfirmed && p.soilPh == null;
    _water = p.conditionsConfirmed ? p.waterSource : null;
    _reliability = p.conditionsConfirmed ? p.waterReliability : null;
    _month = p.plantingMonth;
    _soil = p.soilType;
  }

  void _profileUpdated() {
    if (!_dirty && mounted) setState(_load);
  }

  @override
  void dispose() {
    widget.repository.removeListener(_profileUpdated);
    _land.dispose();
    _ph.dispose();
    super.dispose();
  }

  Widget _choice(
    String label,
    String? value,
    Map<String, String> choices,
    ValueChanged<String?> changed, {
    bool required = true,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: DropdownButtonFormField<String>(
        key: ValueKey('$label:$value'),
        initialValue: choices.containsKey(value) ? value : null,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
        ),
        items: choices.entries
            .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
            .toList(),
        validator: (v) => required && v == null ? 'Please select $label' : null,
        onChanged: _saving
            ? null
            : (v) => setState(() {
                _dirty = true;
                changed(v);
              }),
      ),
    );
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    if (!_confirmed) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please confirm these are your farm details.'),
        ),
      );
      return;
    }
    setState(() => _saving = true);
    final saved = await widget.repository.updateProfile(
      district: _district,
      totalLandAcres: double.parse(_land.text),
      waterSource: _water,
      isRainfed: _water == 'rainfall',
      waterReliability: _reliability,
      plantingMonth: _month,
      soilPh: _unknownPh ? null : double.parse(_ph.text),
      clearSoilPh: _unknownPh,
      soilType: _soil == 'unknown' ? null : _soil,
      clearSoilType: _soil == null || _soil == 'unknown',
      conditionsConfirmed: true,
    );
    if (!mounted) return;
    setState(() => _saving = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          saved
              ? 'Farm setup saved. Recommendations updated.'
              : widget.repository.profileSaveError ?? 'Could not save farm setup. Check your connection and try again.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const districts = [
      'Ampara',
      'Anuradhapura',
      'Badulla',
      'Batticaloa',
      'Colombo',
      'Galle',
      'Gampaha',
      'Hambantota',
      'Jaffna',
      'Kalutara',
      'Kandy',
      'Kegalle',
      'Kilinochchi',
      'Kurunegala',
      'Mannar',
      'Matale',
      'Matara',
      'Monaragala',
      'Mullaitivu',
      'Nuwara Eliya',
      'Polonnaruwa',
      'Puttalam',
      'Ratnapura',
      'Trincomalee',
      'Vavuniya',
    ];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Form(
          key: _form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Farm setup', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              const Text(
                'First enter your farm conditions. Enter your measured soil pH or explicitly choose “I do not know”. We generate recommendations only after you save and confirm these details.',
              ),
              _choice('District', _district, {
                for (final d in districts) d: d,
              }, (v) => _district = v),
              TextFormField(
                controller: _land,
                enabled: !_saving,
                decoration: const InputDecoration(
                  labelText: 'Land area (acres)',
                ),
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                onChanged: (_) => _dirty = true,
                validator: (v) {
                  final n = double.tryParse(v ?? '');
                  return n == null ||
                          !n.isFinite ||
                          n <= 0 ||
                          n * 0.404686 > 100
                      ? 'Enter a positive area up to 247.10 acres'
                      : null;
                },
              ),
              _choice('Water source', _water, const {
                'rainfall': 'Rainfall only',
                'canal_tank': 'Canal / tank',
                'well': 'Well',
                'other': 'Other',
              }, (v) => _water = v),
              _choice('Water reliability', _reliability, const {
                'reliable': 'Reliable',
                'limited': 'Limited',
                'uncertain': 'Uncertain / I do not know',
              }, (v) => _reliability = v),
              _choice('Planting month', _month?.toString(), const {
                '1': 'January',
                '2': 'February',
                '3': 'March',
                '4': 'April',
                '5': 'May',
                '6': 'June',
                '7': 'July',
                '8': 'August',
                '9': 'September',
                '10': 'October',
                '11': 'November',
                '12': 'December',
              }, (v) => _month = int.tryParse(v ?? '')),
              _choice(
                'Soil type (optional)',
                _soil,
                const {
                  'unknown': 'I do not know',
                  'reddish_brown_earth': 'Reddish brown earth',
                  'low_humic_gley': 'Low humic gley',
                  'alluvial': 'Alluvial',
                  'regosol': 'Regosol',
                },
                (v) => _soil = v,
                required: false,
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('I do not know my soil pH'),
                value: _unknownPh,
                onChanged: _saving
                    ? null
                    : (v) => setState(() {
                        _dirty = true;
                        _unknownPh = v!;
                      }),
              ),
              if (!_unknownPh)
                TextFormField(
                  controller: _ph,
                  enabled: !_saving,
                  decoration: const InputDecoration(
                    labelText: 'Measured soil pH (0–14)',
                  ),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  onChanged: (_) => _dirty = true,
                  validator: (v) {
                    final n = double.tryParse(v ?? '');
                    return n == null || !n.isFinite || n < 0 || n > 14
                        ? 'Enter a measured pH from 0 to 14, or choose unknown'
                        : null;
                  },
                ),
              const SizedBox(height: 8),
              const Text(
                'Unknown soil and climate conditions are excluded from scoring. Water source alone does not verify available water quantity.',
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('I confirm these details describe my farm.'),
                value: _confirmed,
                onChanged: _saving
                    ? null
                    : (v) => setState(() {
                        _dirty = true;
                        _confirmed = v!;
                      }),
              ),
              FilledButton(
                onPressed: _saving ? null : _save,
                child: Text(
                  _saving ? 'Saving…' : 'Save and get recommendations',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
