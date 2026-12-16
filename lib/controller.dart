// Versión 2026.12.3
import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'constants.dart';
import 'models.dart';
import 'services.dart';

class AlarmController extends ChangeNotifier {
  Config?          _config;
  AlarmStateData?  _stateData;
  DateTime?        _lastFetch;
  bool             _loading        = true;
  Config?          _refrescando;   // configuración con la que hay un sondeo en curso
  bool             _actionBusy     = false;
  bool             _wsConnected    = false;
  String?          _error;
  Map<String, Map<String, dynamic>> _zoneRaw = {}; // estado+atributos de zonas y marcas de robot
  Map<String, String> _sensorNames = {};            // entidad -> nombre legible
  DateTime? _nombresReintento;                      // próximo reintento de nombres fallidos
  String? _aviso;                                   // mensaje único para la pantalla

  // Orden de lectura por entidad: cada evento WS y cada consulta REST toma un turno
  // al empezar, y una respuesta lenta no pisa un dato con turno posterior
  int _turno = 0;
  final Map<String, int> _turnos = {};
  bool _aceptar(String id, int turno) {
    if (turno < (_turnos[id] ?? 0)) return false;
    _turnos[id] = turno;
    return true;
  }

  HaWebSocketService? _ws;
  Timer?  _pollTimer;
  Timer?  _countdownTimer;
  Timer?  _lastFetchTimer;

  // Getters
  Config?         get config      => _config;
  AlarmStateData? get stateData   => _stateData;
  DateTime?       get lastFetch   => _lastFetch;
  bool            get loading     => _loading;
  bool            get actionBusy  => _actionBusy;
  bool            get showArmModes => _config?.showArmModes ?? false;
  String?         get error       => _error;

  /// Zonas conocidas (solo las que existen en HA)
  List<ZoneData> get zones => [
    for (final d in kZones)
      if (_zoneRaw.containsKey(d.entityId))
        ZoneData(
          def: d,
          state: parseState(_zoneRaw[d.entityId]!['state'] as String? ?? 'unknown'),
          autoDisarmed: d.autoFlagEntity != null &&
              _zoneRaw[d.autoFlagEntity]?['state'] == 'on',
          openSensors: sensorsFromAttr(_attrs(d.entityId)['open_sensors']),
          bypassedSensors: sensorsFromAttr(_attrs(d.entityId)['bypassed_sensors']),
        ),
  ];

  Map<String, dynamic> _attrs(String id) =>
      _zoneRaw[id]?['attributes'] as Map<String, dynamic>? ?? const {};

  static const _armados = {
    AlarmState.armedAway, AlarmState.armedHome, AlarmState.armedNight,
    AlarmState.armedCustomBypass,
  };

  /// Estados de las zonas, o null si falta alguna por conocer
  Set<AlarmState>? get _estadosZonas {
    final zs = zones;
    if (zs.length < kZones.length || zs.any((z) => z.state == AlarmState.unknown)) return null;
    return {for (final z in zs) z.state};
  }

  /// Unas zonas armadas y otras no
  bool get partial {
    final e = _estadosZonas;
    return e != null && e.contains(AlarmState.disarmed) && e.any(_armados.contains) &&
        !e.any((s) => s == AlarmState.triggered || s == AlarmState.pending || s == AlarmState.arming);
  }

  /// Estado a mostrar. Alarmo no actualiza la alarma general cuando las zonas
  /// están mezcladas, así que se deduce de las zonas; sin ellas, el general.
  AlarmStateData? get viewData {
    final master = _stateData;
    final e = _estadosZonas;
    if (master == null || e == null) return master;
    final estado = [AlarmState.triggered, AlarmState.pending, AlarmState.arming]
            .where(e.contains).firstOrNull ??
        e.where(_armados.contains).firstOrNull ??
        AlarmState.disarmed;
    if (estado == master.state) return master;
    final zona = zones.firstWhere((z) => z.state == estado);
    return parseStateData(_zoneRaw[zona.def.entityId]!); // trae su cuenta atrás
  }

  /// Zonas de `ids` sobre las que aún hay que actuar
  List<String> pendingZones(List<String> ids, {required bool arm}) {
    final estados = {for (final z in zones) z.def.entityId: z.state};
    return ids.where((id) {
      final s = estados[id];
      if (s == null || s == AlarmState.unknown) return true;
      return arm ? s == AlarmState.disarmed : s != AlarmState.disarmed;
    }).toList();
  }

  /// Nombres legibles de sensores ya consultados
  Map<String, String> get sensorNames => _sensorNames;

  /// Anota en el historial los cambios de estado de una zona. Ignora la
  /// primera lectura (sin estado previo) para no llenarlo de ruido.
  void _registrarZona(String id, Map<String, dynamic>? antes, Map<String, dynamic> ahora) {
    final nuevo = ahora['state'] as String?;
    if (antes == null || nuevo == null || antes['state'] == nuevo) return;
    for (final d in kZones) {
      if (d.entityId == id) {
        HistoryService.add(parseState(nuevo), zone: d.label,
            robot: d.autoFlagEntity != null && _zoneRaw[d.autoFlagEntity]?['state'] == 'on');
      } else if (d.autoFlagEntity == id && nuevo == 'on') {
        HistoryService.markRobot(d.label);
        final m = viewData?.state;
        if (m == AlarmState.arming || m == AlarmState.armedAway || m == AlarmState.armedHome ||
            m == AlarmState.armedNight || m == AlarmState.armedCustomBypass) {
          _aviso = '🤖 ${d.label} desarmada: el robot estaba limpiando';
        }
      }
    }
  }

  /// Resumen para el widget: solo zonas que difieren de la maestra
  String _zonesSummary() {
    final master = viewData?.state;
    return zones
        .where((z) => z.state != master && z.state != AlarmState.unknown)
        .map((z) => '${z.autoDisarmed ? '🤖 ' : ''}${z.def.short} '
            '${(stateInfo[z.state]!['label'] as String).toLowerCase()}')
        .join(' · ');
  }

  void _pushWidget() {
    final s = viewData?.state;
    if (s != null) WidgetService.update(s, zones: _zonesSummary(), partial: partial);
  }

  /// Consulta una sola vez el nombre de los sensores abiertos/anulados nuevos
  Future<void> _loadSensorNames() async {
    if (_config == null || !_config!.isValid) return;
    final ahora = DateTime.now();
    final reintentar = _nombresReintento == null || ahora.isAfter(_nombresReintento!);
    final ids = <String>{
      ...?_stateData?.openSensors,
      for (final z in zones) ...[...z.openSensors, ...z.bypassedSensors],
    }.where((i) => !_sensorNames.containsKey(i) || (reintentar && _sensorNames[i]!.isEmpty)).toList();
    if (ids.isEmpty) return;
    _nombresReintento = ahora.add(const Duration(minutes: kSensorNameRetryMinutes));
    _sensorNames = {..._sensorNames, ...await HaService(_config!).getFriendlyNames(ids)};
    notifyListeners();
  }

  /// Mensaje de un solo uso para mostrar en pantalla (null si no hay)
  String? takeAviso() {
    final a = _aviso;
    _aviso = null;
    return a;
  }

  @visibleForTesting
  void setConfigForTest(Config c) => _config = c;
  @visibleForTesting
  void setStateForTest(AlarmStateData d) => _stateData = d;
  @visibleForTesting
  void onWsEntityForTest(String id, Map<String, dynamic> s) => _onWsEntity(id, s);
  @visibleForTesting
  String zonesSummaryForTest() => _zonesSummary();

  /// Zonas desarmadas por la automatización de robots
  List<ZoneData> get robotZones => zones.where((z) => z.autoDisarmed).toList();

  /// Crea el servicio WebSocket (una sola vez) con sus callbacks.
  void _ensureWs() {
    _ws ??= HaWebSocketService(
      onEntityChanged: _onWsEntity,
      onConnectionChanged: (c) {
        if (c == _wsConnected) return; // evita notificar y reprogramar sin cambio
        _wsConnected = c;
        notifyListeners();
        // Con WS conectado basta un sondeo lento; sin él, el rápido
        _startPolling(c ? kPollWsSeconds : kPollSeconds);
        if (c) _refresh(); // resincroniza lo perdido durante la desconexión
      },
      onAuthError: () {
        _error = 'Token no válido';
        notifyListeners();
      },
    );
  }

  Future<void> init() async {
    _config = await Config.load();
    if (_config!.isValid) {
      final cache = await StateCache.load();
      _stateData = cache?.$1;
      _lastFetch = cache?.$2;
      _loading = false;
      notifyListeners();

      _ensureWs();
      await _refresh();
      _initWs();
      _startPolling();
      // Solo refresca la etiqueta "Hace Xs", no cada segundo
      _lastFetchTimer = Timer.periodic(
          const Duration(seconds: kLabelRefreshSeconds), (_) {
        if (_stateData != null && !(_stateData!.hasCountdown)) notifyListeners();
      });
    } else {
      _loading = false;
      notifyListeners();
    }
    FcmRegistrationService.sync();
  }

  Future<void> _initWs() async {
    if (_config == null || !_config!.isValid) return;
    try {
      await _ws?.connect(_config!.url, _config!.token, _watchedEntities());
    } catch (e) {
      debugPrint('[Controller] WS init error: $e');
    }
  }

  /// Enruta un evento del WebSocket: alarma maestra o zona/marca de robot
  void _onWsEntity(String id, Map<String, dynamic> s) {
    _aceptar(id, ++_turno);
    if (id == _config?.entityId) {
      _onWsState(parseStateData(s));
      return;
    }
    final antes = _zoneRaw[id];
    _zoneRaw = {..._zoneRaw, id: s};
    _registrarZona(id, antes, s);
    _updateCountdownTimer(viewData);
    notifyListeners();
    _pushWidget();
    _loadSensorNames();
  }

  /// Entidades que escucha el WebSocket (filtradas en el servidor)
  List<String> _watchedEntities() => [
    _config!.entityId,
    for (final z in kZones) ...[z.entityId, if (z.autoFlagEntity != null) z.autoFlagEntity!],
  ];

  Future<void> _refreshZones() async {
    if (_config == null || !_config!.isValid) return;
    final cfg   = _config!;
    final turno = ++_turno;
    final nuevo = await HaService(cfg).getZoneStates();
    if (!identical(cfg, _config)) return; // se cambió la configuración mientras tanto
    nuevo.removeWhere((id, _) => !_aceptar(id, turno));
    final antes = _zoneRaw;
    _zoneRaw = {...antes, ...nuevo}; // si una petición falla, se conserva lo anterior
    for (final e in nuevo.entries) {
      _registrarZona(e.key, antes[e.key], e.value);
    }
    _updateCountdownTimer(viewData);
    notifyListeners();
    _pushWidget();
    _loadSensorNames();
  }

  /// Arma una zona que no se rearmó sola tras la limpieza del robot
  Future<void> armZone(ZoneDef zone) => applyZones([zone.entityId], arm: true);

  /// Arma o desarma las zonas indicadas. Armar nunca desarma las demás.
  Future<void> applyZones(List<String> ids, {required bool arm}) => _ejecutar(() async {
    final svc = HaService(_config!);
    final total = ids.length == kZones.length;
    final general = _stateData?.state;
    // La alarma general solo acepta la orden en ciertos estados; usarla cuando
    // se puede mantiene sus avisos de Alarmo
    if (total && arm && general == AlarmState.disarmed) {
      await svc.armAway();
    } else {
      if (total && !arm && general != AlarmState.disarmed) {
        await svc.disarm();
        await _esperarYRefrescar();
      }
      final pendientes = pendingZones(ids, arm: arm);
      if (pendientes.isNotEmpty) {
        arm ? await svc.armZones(pendientes) : await svc.disarmZones(pendientes);
      }
    }
    final desde = ++_turno;
    await _esperarYRefrescar();
    _comprobar(ids, arm: arm, desde: desde);
  });

  /// HA responde "correcto" aunque Alarmo rechace la orden: se mira el resultado.
  /// Una zona sin lectura posterior a la orden (turno `desde`) no se da por fallida.
  void _comprobar(List<String> ids, {required bool arm, required int desde}) {
    final fallidas = zones.where((z) => ids.contains(z.def.entityId) &&
        (arm ? z.state == AlarmState.disarmed : z.state != AlarmState.disarmed)).toList();
    if (fallidas.isEmpty) return;
    final sinLeer = fallidas.where((z) => (_turnos[z.def.entityId] ?? 0) < desde);
    if (sinLeer.isNotEmpty) {
      throw StateError('Orden enviada, pero no se pudo comprobar: '
          '${sinLeer.map((z) => z.def.label).join(', ')}');
    }
    final nombres = fallidas.map((z) => z.def.label).join(', ');
    final abiertos = {for (final z in fallidas) ...z.openSensors}
        .map((i) => _sensorNames[i]?.isNotEmpty == true ? _sensorNames[i]! : i)
        .join(', ');
    throw StateError(arm
        ? 'No se pudo armar: $nombres${abiertos.isEmpty ? '' : ' (abiertos: $abiertos)'}'
        : 'No se pudo desarmar: $nombres (revisa el código)');
  }

  Future<void> _esperarYRefrescar() async {
    await Future.delayed(const Duration(milliseconds: 800));
    await _refresh();
    await _refreshZones();
  }

  Future<void> _ejecutar(Future<void> Function() orden) async {
    _actionBusy = true;
    notifyListeners();
    try {
      await orden();
      await FeedbackService.confirm();
    } catch (e) {
      await FeedbackService.error();
      rethrow;
    } finally {
      _actionBusy = false;
      notifyListeners();
    }
  }

  void _onWsState(AlarmStateData data) {
    if (_stateData?.state != data.state) {
      HistoryService.add(data.state);
    }
    _stateData = data;
    _lastFetch = DateTime.now();
    _error = null;
    _updateCountdownTimer(viewData);
    _pushWidget();
    StateCache.save(data);
    notifyListeners();
    _loadSensorNames();
  }

  void _startPolling([int? interval]) {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(
      Duration(seconds: interval ?? kPollSeconds),
      (_) => _refresh(),
    );
  }

  Future<void> refresh() => _refresh();

  Future<void> _refresh() async {
    final cfg = _config;
    if (cfg == null || !cfg.isValid || identical(_refrescando, cfg)) return;
    _refrescando = cfg;
    try {
      const maxRetries = kMaxRetries;
      int delay = 1;
      for (int attempt = 1; attempt <= maxRetries; attempt++) {
        try {
          final turno = ++_turno;
          final data  = await HaService(cfg).getState();
          if (!identical(cfg, _config)) return; // se cambió la configuración mientras tanto
          if (_aceptar(cfg.entityId, turno)) {
            if (_stateData?.state != data.state) HistoryService.add(data.state);
            _stateData = data;
            StateCache.save(data);
          }
          _lastFetch = DateTime.now();
          _loading   = false;
          _error     = null;
          _updateCountdownTimer(viewData);
          _pushWidget();
          notifyListeners();
          _refreshZones();
          return;
        } catch (e) {
          if (!identical(cfg, _config)) return;
          final tokenMalo = e is HaHttpException && e.statusCode == 401;
          if (tokenMalo || attempt == maxRetries) {
            _error = tokenMalo ? 'Token no válido' : 'Sin conexión';
            _loading = false;
            notifyListeners();
            return; // con un token malo, reintentar no sirve
          } else {
            await Future.delayed(Duration(seconds: delay));
            delay *= 2;
          }
        }
      }
    } finally {
      if (identical(_refrescando, cfg)) _refrescando = null;
    }
  }

  void _updateCountdownTimer(AlarmStateData? data) {
    _countdownTimer?.cancel();
    if (data != null && data.hasCountdown) {
      _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        notifyListeners();
        if ((viewData?.remaining ?? 0) == 0) _countdownTimer?.cancel();
      });
    }
  }

  /// Modos de armado adicionales (Casa, Noche, Vacaciones) sobre la alarma general
  Future<void> execute(String action) => _ejecutar(() async {
    final svc = HaService(_config!);
    switch (action) {
      case 'arm_home':      await svc.armHome();         break;
      case 'arm_night':     await svc.armNight();        break;
      case 'arm_vacation':  await svc.armCustomBypass(); break;
    }
    await _esperarYRefrescar();
  });

  Future<void> reloadConfig() async {
    _config = await Config.load();
    FcmRegistrationService.sync(); // por si cambió el nombre del dispositivo
    await _ws?.disconnect();
    _wsConnected = false;
    // Lo que se sabía puede ser de otro servidor o entidad: se empieza de cero
    _stateData = null;
    _lastFetch = null;
    _error = null;
    _zoneRaw = {};
    _turnos.clear();
    _loading = _config!.isValid;
    notifyListeners();
    if (_config!.isValid) {
      _ensureWs();
      _lastFetchTimer ??= Timer.periodic(
          const Duration(seconds: kLabelRefreshSeconds), (_) {
        if (_stateData != null && !(_stateData!.hasCountdown)) notifyListeners();
      });
      await _refresh();
      _initWs();
      _startPolling();
    } else {
      _pollTimer?.cancel();
    }
  }

  String lastFetchLabel() {
    if (_lastFetch == null) return '';
    final secs = DateTime.now().difference(_lastFetch!).inSeconds;
    if (secs < 5)  return 'Ahora mismo';
    if (secs < 60) return 'Hace ${secs}s';
    final mins = secs ~/ 60;
    if (mins < 60) return 'Hace ${mins}min';
    if (mins < 24 * 60) return 'Hace ${mins ~/ 60}h';
    return 'Hace ${mins ~/ (24 * 60)}d';
  }

  @override
  void dispose() {
    _ws?.disconnect();
    _pollTimer?.cancel();
    _countdownTimer?.cancel();
    _lastFetchTimer?.cancel();
    super.dispose();
  }
}
