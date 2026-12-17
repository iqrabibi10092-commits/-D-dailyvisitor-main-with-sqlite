import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../../models/provider_customer_model.dart';
import '../../models/provider_location_history_model.dart';
import '../../services/api_service.dart';
import '../../services/global.dart';
import '../../services/map_search_service.dart';
import '../../widgets/map_search_bar.dart';
import '../../widgets/offline_aware_tile_layers.dart';
import '../../widgets/profile_avatar.dart';
import 'provider_google_map_screen.dart';

typedef ApiGetFn = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? queryParameters,
  Map<String, String>? headers,
});

typedef ApiPostFn = Future<dynamic> Function(
  String endpoint, {
  Map<String, dynamic>? body,
  Map<String, String>? headers,
});

class ProviderIAmHereScreen extends StatefulWidget {
  final ApiGetFn? apiGet;
  final ApiPostFn? apiPost;
  final LatLng? initialLocation;

  const ProviderIAmHereScreen({
    super.key,
    this.apiGet,
    this.apiPost,
    this.initialLocation,
  });

  @override
  State<ProviderIAmHereScreen> createState() => ProviderIAmHereScreenState();
}

class ProviderIAmHereScreenState extends State<ProviderIAmHereScreen> {
  LatLng? selectedLocation;
  LatLng? lastSavedLocation;
  bool isSavingLocation = false;
  late final MapController _mapController;

  List<ProviderCustomerModel> activeCustomers = [];
  bool isLoadingData = true;
  String? loadError;
  ProviderCustomerModel? selectedCustomer;
  LatLng? _searchedLocation;
  String? _searchedPlaceTitle;

  // Default camera center (Rawalpindi City Center) — view only, never saved as selection
  static const LatLng _defaultCenter = LatLng(33.5970, 73.0550);

  @override
  void initState() {
    super.initState();
    _mapController = MapController();
    if (widget.initialLocation != null) {
      selectedLocation = widget.initialLocation;
    }
    loadData();
  }

  @override
  void dispose() {
    _mapController.dispose();
    super.dispose();
  }

  // ============================================================
  // LOAD PROVIDER'S LATEST SAVED LOCATION & ACTIVE CUSTOMERS
  // ============================================================
  Future<void> loadData() async {
    final userId = currentUser?.userId;
    if (userId == null) {
      if (mounted) {
        setState(() {
          isLoadingData = false;
          loadError = "Provider account could not be identified.";
        });
      }
      return;
    }

    setState(() {
      isLoadingData = true;
      loadError = null;
    });

    try {
      final getter = widget.apiGet ??
          (endpoint, {queryParameters, headers}) => ApiService.get(
                endpoint,
                queryParameters: queryParameters,
                headers: headers,
              );

      // 1. Retrieve latest saved Provider location
      LatLng? savedLoc;
      try {
        final locRes = await getter(
          '/api/provider/location-history',
          queryParameters: {'provider_user_id': '$userId'},
        );
        if (locRes is Map && locRes['history'] is List) {
          final historyList = (locRes['history'] as List)
              .whereType<Map>()
              .map((item) => ProviderLocationHistoryModel.fromJson(
                  Map<String, dynamic>.from(item)))
              .toList();
          if (historyList.isNotEmpty) {
            final latest = historyList.first;
            savedLoc = LatLng(latest.latitude, latest.longitude);
          }
        }
      } catch (_) {
        // Fallback or ignore if history request fails
      }

      // 2. Retrieve active subscribed customers for this authenticated provider
      List<ProviderCustomerModel> customersList = [];
      try {
        final custRes = await getter(
          '/api/provider/customers/$userId',
          headers: {'x-user-id': '$userId'},
        );
        if (custRes is Map && custRes['customers'] is List) {
          customersList = (custRes['customers'] as List)
              .whereType<Map>()
              .map((item) {
                final map = Map<String, dynamic>.from(item);
                if (map['address'] is Map) {
                  map['address'] =
                      Map<String, dynamic>.from(map['address'] as Map);
                }
                return ProviderCustomerModel.fromJson(map);
              })
              .where((c) => c.hasValidCoordinates)
              .toList();
        }
      } catch (_) {
        // Fallback or ignore if customers request fails
      }

      if (!mounted) return;

      setState(() {
        isLoadingData = false;
        lastSavedLocation = savedLoc;
        selectedLocation = widget.initialLocation ?? savedLoc;
        activeCustomers = customersList;
      });

      // Move camera to provider location or first customer location or default center
      WidgetsBinding.instance.addPostFrameCallback((_) {
        try {
          final target = selectedLocation ??
              (activeCustomers.isNotEmpty
                  ? LatLng(activeCustomers.first.address.latitude!,
                      activeCustomers.first.address.longitude!)
                  : _defaultCenter);
          _mapController.move(target, 14.0);
        } catch (_) {}
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        isLoadingData = false;
        loadError = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  // ============================================================
  // AUTO-SAVE LOCATION ON MAP TAP
  // ============================================================
  void handleMapTap(LatLng point) {
    if (isSavingLocation) return;

    // Prevent duplicate request if tapping the same point
    if (lastSavedLocation != null) {
      final double dLat = (point.latitude - lastSavedLocation!.latitude).abs();
      final double dLon = (point.longitude - lastSavedLocation!.longitude).abs();
      if (dLat < 0.00005 && dLon < 0.00005) {
        return;
      }
    }

    setState(() {
      selectedLocation = point;
      selectedCustomer = null; // dismiss any customer popup on tap
    });

    try {
      _mapController.move(point, _mapController.camera.zoom);
    } catch (_) {}

    _autoSaveLocation(point);
  }

  void _onMapTapped(TapPosition tapPosition, LatLng point) {
    handleMapTap(point);
  }

  Future<void> _autoSaveLocation(LatLng point) async {
    final userId = currentUser?.userId;
    if (userId == null) {
      _showMessage("User is not logged in.", isError: true);
      return;
    }

    setState(() => isSavingLocation = true);

    try {
      final poster = widget.apiPost ??
          (endpoint, {body, headers}) => ApiService.post(
                endpoint,
                body: body,
              );

      final payload = {
        'provider_user_id': userId,
        'latitude': point.latitude,
        'longitude': point.longitude,
      };

      final res = await poster(
        '/api/provider/location-history',
        body: payload,
      );

      if (!mounted) return;

      final message = res is Map && res['message'] != null
          ? res['message'].toString()
          : "Location saved successfully.";

      setState(() {
        lastSavedLocation = point;
        selectedLocation = point;
        isSavingLocation = false;
      });

      _showMessage(message, isError: false);
    } catch (e) {
      if (!mounted) return;
      final err = e.toString().replaceFirst('Exception: ', '');
      setState(() => isSavingLocation = false);
      _showMessage("Failed to save location: $err", isError: true);
    }
  }

  void _showMessage(String text, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          backgroundColor:
              isError ? Colors.red.shade700 : Colors.green.shade700,
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final LatLng initialCameraPosition =
        selectedLocation ?? lastSavedLocation ?? _defaultCenter;

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: const Text(
          "I Am Here",
          style: TextStyle(fontWeight: FontWeight.bold, color: Colors.white),
        ),
        centerTitle: true,
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Open in Google Maps',
            icon: const Icon(Icons.map_rounded),
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) => const ProviderGoogleMapScreen(),
                ),
              ).then((_) => loadData());
            },
          ),
          IconButton(
            tooltip: "Refresh",
            icon: const Icon(Icons.refresh),
            onPressed: isLoadingData ? null : loadData,
          ),
        ],
      ),
      body: Stack(
        children: [
          // 1. FULL-SCREEN INTERACTIVE MAP
          FlutterMap(
            mapController: _mapController,
            options: MapOptions(
              initialCenter: initialCameraPosition,
              initialZoom: 14.0,
              minZoom: 4.5,
              maxZoom: 18.0,
              onTap: _onMapTapped,
              onSecondaryTap: _onMapTapped,
              onLongPress: _onMapTapped,
              interactionOptions: const InteractionOptions(
                flags: InteractiveFlag.all,
              ),
            ),
            children: [
              const OfflineAwareTileLayers(),
              MarkerLayer(
                markers: [
                  // PROVIDER'S MARKER (Distinct Blue Style with "You" Badge)
                  if (selectedLocation != null)
                    Marker(
                      point: selectedLocation!,
                      width: 70,
                      height: 70,
                      alignment: Alignment.topCenter,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.blue.shade700,
                              borderRadius: BorderRadius.circular(8),
                              boxShadow: const [
                                BoxShadow(
                                  color: Colors.black26,
                                  blurRadius: 4,
                                  offset: Offset(0, 2),
                                ),
                              ],
                            ),
                            child: const Text(
                              "You",
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Icon(
                            Icons.person_pin_circle_rounded,
                            size: 38,
                            color: Colors.blue.shade700,
                          ),
                        ],
                      ),
                    ),

                  // ACTIVE CUSTOMER MARKERS (Distinct Deep Orange Style)
                  for (final customer in activeCustomers)
                    Marker(
                      point: LatLng(customer.address.latitude!,
                          customer.address.longitude!),
                      width: 65,
                      height: 65,
                      alignment: Alignment.topCenter,
                      child: GestureDetector(
                        onTap: () {
                          setState(() {
                            selectedCustomer = customer;
                          });
                        },
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.deepOrange.shade700,
                                borderRadius: BorderRadius.circular(6),
                                boxShadow: const [
                                  BoxShadow(
                                    color: Colors.black26,
                                    blurRadius: 4,
                                    offset: Offset(0, 1),
                                  ),
                                ],
                              ),
                              child: Text(
                                customer.residentName.trim().split(' ').first,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.bold,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Icon(
                              Icons.location_on,
                              size: 34,
                              color: Colors.deepOrange.shade700,
                            ),
                          ],
                        ),
                      ),
                    ),

                  // RED SEARCH PIN MARKER (Separate from Provider "You" and customer markers)
                  if (_searchedLocation != null)
                    buildRedSearchPinMarker(
                      point: _searchedLocation!,
                      label: _searchedPlaceTitle,
                    ),
                ],
              ),
            ],
          ),

          // 2. TOP STATUS & SEARCH OVERLAY
          Positioned(
            top: 12,
            left: 12,
            right: 12,
            child: Column(
              children: [
                MapSearchBar(
                  dense: true,
                  hintText: 'Search city, area, market, street...',
                  onPlaceSelected: (place) {
                    final lat = double.tryParse(place['latitude']?.toString() ?? '');
                    final lon = double.tryParse(place['longitude']?.toString() ?? '');
                    if (lat == null || lon == null) return;
                    final pt = LatLng(lat, lon);
                    setState(() {
                      _searchedLocation = pt;
                      _searchedPlaceTitle = place['name']?.toString() ?? 'Selected Place';
                    });
                    _mapController.move(pt, MapSearchService.recommendedZoomForPlace(place));
                  },
                  onClear: () {
                    setState(() {
                      _searchedLocation = null;
                      _searchedPlaceTitle = null;
                    });
                  },
                ),
                const SizedBox(height: 8),
                // Tap Guidance & Saving Banner
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.95),
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.08),
                        blurRadius: 8,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      if (isSavingLocation)
                        const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.blue,
                          ),
                        )
                      else
                        const Icon(Icons.touch_app,
                            color: Colors.blue, size: 20),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          isSavingLocation
                              ? "Saving selected location to database..."
                              : "Tap anywhere on the map to set your location (auto-saves).",
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: isSavingLocation
                                ? Colors.blue.shade900
                                : Colors.black87,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 8),

                // Active Customers Count or Empty-State Chip
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    // Customers summary badge
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: activeCustomers.isNotEmpty
                            ? Colors.deepOrange.shade50
                            : Colors.grey.shade100,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: activeCustomers.isNotEmpty
                              ? Colors.deepOrange.shade200
                              : Colors.grey.shade300,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.05),
                            blurRadius: 4,
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.groups,
                            size: 16,
                            color: activeCustomers.isNotEmpty
                                ? Colors.deepOrange.shade700
                                : Colors.grey.shade600,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            activeCustomers.isNotEmpty
                                ? "${activeCustomers.length} Active Customer${activeCustomers.length > 1 ? 's' : ''}"
                                : "No active customers with saved locations",
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: activeCustomers.isNotEmpty
                                  ? Colors.deepOrange.shade900
                                  : Colors.grey.shade700,
                            ),
                          ),
                        ],
                      ),
                    ),

                    // Provider "You" indicator badge
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: selectedLocation != null
                            ? Colors.blue.shade50
                            : Colors.grey.shade100,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: selectedLocation != null
                              ? Colors.blue.shade200
                              : Colors.grey.shade300,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.05),
                            blurRadius: 4,
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.person_pin_circle,
                            size: 16,
                            color: selectedLocation != null
                                ? Colors.blue.shade700
                                : Colors.grey.shade600,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            selectedLocation != null
                                ? "Location Saved"
                                : "Location Not Set",
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: selectedLocation != null
                                  ? Colors.blue.shade900
                                  : Colors.grey.shade700,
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

          // 3. BOTTOM OVERLAY: CUSTOMER INFO CARD OR COORDINATES BAR
          if (selectedCustomer != null)
            Positioned(
              bottom: 16,
              left: 12,
              right: 12,
              child: Card(
                elevation: 6,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          ProfileAvatar(
                            imageUrl: selectedCustomer!.residentImage,
                            name: selectedCustomer!.residentName,
                            radius: 18,
                            backgroundColor: Colors.deepOrange.shade50,
                            foregroundColor: Colors.deepOrange.shade700,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  selectedCustomer!.residentName,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.black87,
                                  ),
                                ),
                                Text(
                                  selectedCustomer!.services.isNotEmpty
                                      ? selectedCustomer!.services
                                          .map((s) => s.displayService)
                                          .join(', ')
                                      : "Subscribed Service",
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.blue.shade700,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close,
                                size: 20, color: Colors.grey),
                            onPressed: () {
                              setState(() {
                                selectedCustomer = null;
                              });
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      const Divider(height: 1),
                      const SizedBox(height: 8),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.location_on_outlined,
                              size: 16, color: Colors.grey.shade600),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              selectedCustomer!.address.formattedAddress,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: Colors.grey.shade800,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            )
          else if (selectedLocation != null)
            Positioned(
              bottom: 16,
              left: 20,
              right: 20,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.95),
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.08),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.my_location,
                        size: 15, color: Colors.blue.shade700),
                    const SizedBox(width: 6),
                    Text(
                      "Lat: ${selectedLocation!.latitude.toStringAsFixed(5)}, Lon: ${selectedLocation!.longitude.toStringAsFixed(5)}",
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Colors.blueGrey.shade800,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
