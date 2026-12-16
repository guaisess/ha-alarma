// Versión 2026.12.3
import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../constants.dart';
import '../models.dart';
import '../services.dart';
import '../controller.dart';
import '../widgets.dart';
import '../zones_widget.dart';
import '../push_nav.dart';
import 'config_screen.dart';
import 'history_screen.dart';
import 'about_screen.dart';

final flutterLocalNotificationsPlugin = FlutterLocalNotificationsPlugin();

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  final _controller = AlarmController();
  final _zonasKey = GlobalKey();   // para desplazar la lista hasta las zonas
  String? _zonaPendiente;          // zona pedida por una notificación, aún sin mostrar
  String? _zonaResaltada;
  Timer?  _timerResalte;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller.addListener(_onChanged);
    PushNav.zona.addListener(_onPushZona);
    WidgetService.listenActions(_onWidgetAction);
    WidgetService.launchAction().then(_onWidgetAction); // app abierta desde el widget
    _controller.init();
    _initNotifications();
  }

  /// Botón del widget: se guarda y se ejecuta en cuanto la config está cargada
  String? _accionWidget;

  void _onWidgetAction(String? action) {
    if (action == null) return;
    _accionWidget = action;
    _ejecutarAccionWidget();
  }

  /// Pide siempre confirmación antes de actuar; no hace nada hasta que haya config válida
  void _ejecutarAccionWidget() {
    final action = _accionWidget;
    if (action == null || !(_controller.config?.isValid ?? false)) return;
    _accionWidget = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Navigator.of(context).popUntil((r) => r.isFirst);
      if (action == 'arm') {
        _confirmOption(kArmOptions.first, arm: true);
      } else if (action == 'disarm') {
        _confirmOption(kDisarmOptions.first, arm: false);
      }
    });
  }

  /// Una notificación con zona fue tocada: volver a la principal y enfocarla
  void _onPushZona() {
    final z = PushNav.zona.value;
    if (z == null || !mounted) return;
    _zonaPendiente = z;
    Navigator.of(context).popUntil((r) => r.isFirst);
    _intentarEnfocar();
  }

  /// Resalta y muestra la zona pedida en cuanto las zonas están cargadas
  void _intentarEnfocar() {
    final z = _zonaPendiente;
    if (z == null || !_controller.zones.any((e) => e.def.label == z)) return;
    _zonaPendiente = null;
    setState(() => _zonaResaltada = z);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _zonasKey.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(ctx, duration: const Duration(milliseconds: 400),
            alignment: 0.5);
      }
    });
    _timerResalte?.cancel();
    _timerResalte = Timer(const Duration(seconds: 5),
        () { if (mounted) setState(() => _zonaResaltada = null); });
  }

  void _onChanged() {
    if (mounted) setState(() {});
    _intentarEnfocar();
    _ejecutarAccionWidget();
    final aviso = _controller.takeAviso();
    if (aviso != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(aviso), backgroundColor: kBlue));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      Future.delayed(const Duration(milliseconds: 800), _controller.refresh);
    }
  }

  Future<void> _initNotifications() async {
    try {
      final messaging = FirebaseMessaging.instance;
      await messaging.requestPermission(alert: true, badge: true, sound: true);

      final token = await messaging.getToken();
      if (token != null) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('fcm_token', token);
        FcmRegistrationService.sync();
      }

      messaging.onTokenRefresh.listen((newToken) async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('fcm_token', newToken);
        FcmRegistrationService.sync();
      });

      // Tocar el aviso con la app en segundo plano o cerrada
      FirebaseMessaging.onMessageOpenedApp
          .listen((m) => PushNav.abrir(m.data['zona'] as String?));
      final inicial = await messaging.getInitialMessage();
      if (inicial != null) PushNav.abrir(inicial.data['zona'] as String?);

      FirebaseMessaging.onMessage.listen((RemoteMessage message) {
        final n = message.notification;
        if (n == null) return;
        flutterLocalNotificationsPlugin.show(
          id: message.hashCode,
          title: n.title ?? 'Alarma Casa HA',
          body: n.body,
          notificationDetails: const NotificationDetails(
            android: AndroidNotificationDetails(
              kNotifChannelId, kNotifChannelName,
              channelDescription: 'Notificaciones de estado de la alarma',
              importance: Importance.max,
              priority: Priority.high,
              icon: '@mipmap/ic_launcher',
            ),
          ),
          payload: message.data['zona'] as String?, // zona para abrirla al tocar
        );
      });
    } catch (e) {
      debugPrint('[Home] Notification init error: $e');
    }
  }

  Future<void> _goConfig() async {
    final changed = await Navigator.push<bool>(
        context, MaterialPageRoute(builder: (_) => const ConfigScreen()));
    if (changed == true) await _controller.reloadConfig();
  }

  /// Confirmación para armar una zona que el robot dejó desarmada
  void _confirmZone(ZoneData z) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kSurface,
        title: Text('Armar ${z.def.label}',
            style: const TextStyle(color: kText)),
        content: const Text(
            'La zona la desarmó la automatización del robot. '
            'Arma solo si el robot ya no está limpiando.',
            style: TextStyle(color: kSubtext)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              _controller.armZone(z.def).catchError(_mostrarError);
            },
            child: const Text('Armar', style: TextStyle(color: kRed)),
          ),
        ],
      ),
    );
  }

  /// Aviso si hay zonas desarmadas por robots (el armado completo puede quedarse en "Armando")
  String? _robotWarning([List<String>? ids]) {
    final rz = _controller.robotZones
        .where((z) => ids == null || ids.contains(z.def.entityId));
    if (rz.isEmpty) return null;
    return '🤖 Desarmada por robot: ${rz.map((z) => z.def.label).join(', ')}. '
           'El armado puede quedarse en "Armando" hasta que termine la limpieza.';
  }

  void _mostrarError(Object e) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('❌ ${e is StateError ? e.message : 'Error al ejecutar la acción'}'),
        backgroundColor: kRed));
  }

  /// Confirmación de un botón de armado o desarmado por zonas
  void _confirmOption(ZoneOption o, {required bool arm}) {
    // Armar no desarma las zonas excluidas: se avisa de las que siguen armadas
    final siguen = !arm ? '' : _controller.zones
        .where((z) => !o.zones.contains(z.def.entityId) && z.state != AlarmState.disarmed)
        .map((z) => z.def.label).join(', ');
    final avisos = [
      if (siguen.isNotEmpty) '⚠️ Seguirá armada: $siguen. Para desarmarla usa "Desarmar".',
      if (arm) ?_robotWarning(o.zones),
    ];
    _confirm(o.title, arm ? kRed : kGreen, o.icon,
        () => _controller.applyZones(o.zones, arm: arm),
        warning: avisos.isEmpty ? null : avisos.join('\n'));
  }

  /// Fila de botones por zonas; sin las zonas cargadas solo queda el total
  Widget _fila(String titulo, List<ZoneOption> opciones, {required bool arm}) {
    final c = _controller;
    final todas = c.zones.length == kZones.length;
    final visibles = todas ? opciones : opciones.take(1).toList();
    final armadas = {for (final z in c.zones)
      if (z.state != AlarmState.disarmed) z.def.entityId};

    bool activo(ZoneOption o) {
      if (!todas) return false;
      if (arm) return armadas.length == o.zones.length && armadas.containsAll(o.zones);
      return o.zones.length == kZones.length && armadas.isEmpty;
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(titulo, style: const TextStyle(color: kSubtext, fontSize: 12, letterSpacing: 1.2)),
      const SizedBox(height: 8),
      Row(children: [
        for (final o in visibles) ...[
          if (o != visibles.first) const SizedBox(width: 8),
          Expanded(child: _ArmModeChip(
            label: o.label,
            icon: o.icon,
            color: arm ? kRed : kGreen,
            active: activo(o),
            // Sin nada que hacer, el botón no responde
            busy: c.actionBusy || (todas && c.pendingZones(o.zones, arm: arm).isEmpty),
            onTap: () => _confirmOption(o, arm: arm),
          )),
        ],
      ]),
    ]);
  }

  void _confirm(String label, Color color, IconData icon, Future<void> Function() orden, {String? warning}) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => Dialog(
        backgroundColor: kSurface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.15), shape: BoxShape.circle),
              child: Icon(icon, color: color, size: 40)),
            const SizedBox(height: 18),
            const Text('¿Confirmar acción?',
                style: TextStyle(color: kText, fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Text('Se va a aplicar: $label',
                textAlign: TextAlign.center,
                style: const TextStyle(color: kSubtext, fontSize: 14)),
            if (warning != null) ...[
              const SizedBox(height: 12),
              Text(warning,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: kOrange, fontSize: 12)),
            ],
            const SizedBox(height: 28),
            Row(children: [
              Expanded(child: OutlinedButton(
                onPressed: () => Navigator.pop(ctx),
                style: OutlinedButton.styleFrom(
                    foregroundColor: kSubtext,
                    side: const BorderSide(color: kSubtext),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12))),
                child: const Text('Cancelar'),
              )),
              const SizedBox(width: 14),
              Expanded(child: ElevatedButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  orden().catchError(_mostrarError);
                },
                style: ElevatedButton.styleFrom(
                    backgroundColor: color.withValues(alpha: 0.2),
                    foregroundColor: color,
                    side: BorderSide(color: color),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                    elevation: 0),
                child: Text(label,
                    style: const TextStyle(fontWeight: FontWeight.bold)),
              )),
            ]),
          ]),
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.removeListener(_onChanged);
    PushNav.zona.removeListener(_onPushZona);
    _timerResalte?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark       = Theme.of(context).brightness == Brightness.dark;
    final textColor    = isDark ? kText    : const Color(0xFF0f172a);
    final subtextColor = isDark ? kSubtext : const Color(0xFF64748b);

    final c     = _controller;
    final data  = c.viewData;
    final state = data?.state ?? AlarmState.unknown;
    final info  = stateInfo[state]!;
    final color = c.partial ? kOrange : info['color'] as Color;
    final icon  = info['icon'] as IconData;
    final label = c.partial ? 'Armada parcial' : info['label'] as String;
    final isLoading = c.loading && data == null;
    final hasError  = c.error != null && data == null;

    return Scaffold(
      appBar: AppBar(
        backgroundColor: isDark ? kBg : const Color(0xFFf1f5f9),
        elevation: 0,
        title: Text('🏡 Alarma Casa',
            style: TextStyle(
                color: textColor, fontWeight: FontWeight.bold, fontSize: 18)),
        actions: [
          IconButton(
              icon: Icon(Icons.history_rounded, color: subtextColor),
              onPressed: () => Navigator.push(context,
                  MaterialPageRoute(builder: (_) => const HistoryScreen()))),
          IconButton(
              icon: Icon(Icons.info_outline_rounded, color: subtextColor),
              onPressed: () => Navigator.push(context,
                  MaterialPageRoute(builder: (_) => const AboutScreen()))),
          IconButton(
              icon: Icon(Icons.settings_outlined, color: subtextColor),
              onPressed: _goConfig),
        ],
      ),
      body: c.config == null
          ? const Center(
              child: CircularProgressIndicator(strokeWidth: 2, color: kBlue))
          : !(c.config?.isValid ?? false)
              ? NoConfigWidget(onConfig: _goConfig, motivo: c.config?.urlError)
              : RefreshIndicator(
                  onRefresh: c.refresh,
                  color: kBlue,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 30),
                    children: [
                      const SizedBox(height: 60),
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 400),
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                            vertical: 28, horizontal: 20),
                        decoration: BoxDecoration(
                          color: color.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(
                              color: color.withValues(alpha: 0.35), width: 1.5),
                          boxShadow: [BoxShadow(
                              color: color.withValues(alpha: 0.12), blurRadius: 20)],
                        ),
                        child: Column(children: [
                          Icon(icon, color: color, size: 52),
                          const SizedBox(height: 12),
                          Text('Estado actual',
                              style: TextStyle(
                                  color: subtextColor,
                                  fontSize: 12,
                                  letterSpacing: 1.2)),
                          const SizedBox(height: 6),
                          if (isLoading)
                            const CircularProgressIndicator(strokeWidth: 2)
                          else if (hasError)
                            Text(c.error!,
                                style: const TextStyle(
                                    color: kRed,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 18))
                          else
                            Text(label,
                                style: TextStyle(
                                    color: color,
                                    fontSize: 22,
                                    fontWeight: FontWeight.bold)),
                          // Con un estado antiguo en pantalla hay que decir que puede no ser el actual
                          if (c.error != null && data != null) ...[
                            const SizedBox(height: 6),
                            Text('⚠️ ${c.error} · último estado conocido',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                    color: kRed,
                                    fontSize: 13,
                                    fontWeight: FontWeight.bold)),
                          ],
                          if (c.lastFetch != null) ...[
                            const SizedBox(height: 6),
                            Text(c.lastFetchLabel(),
                                style: TextStyle(
                                    color: subtextColor, fontSize: 11)),
                          ],
                          if (data != null && data.hasCountdown) ...[
                            const SizedBox(height: 14),
                            CountdownBar(data: data, color: color),
                          ],
                          if (data != null &&
                              data.openSensors.isNotEmpty &&
                              (state == AlarmState.arming ||
                                  state == AlarmState.triggered ||
                                  state == AlarmState.pending ||
                                  (state == AlarmState.disarmed &&
                                      DateTime.now().difference(data.lastChanged).inMinutes <
                                          kOpenSensorsDisarmedMinutes))) ...[
                            const SizedBox(height: 14),
                            OpenSensorsWarning(sensors: data.openSensors, names: c.sensorNames),
                          ],
                        ]),
                      ),
                      const SizedBox(height: 32),
                      _fila('ARMAR', kArmOptions, arm: true),
                      const SizedBox(height: 18),
                      _fila('DESARMAR', kDisarmOptions, arm: false),
                      if (c.showArmModes && state == AlarmState.disarmed) ...[
                        const SizedBox(height: 12),
                        _ArmModesRow(controller: c, onConfirm: (action, label, color, icon) =>
                            _confirm(label, color, icon, () => _controller.execute(action))),
                      ],
                      if (state == AlarmState.arming && _robotWarning() != null) ...[
                        const SizedBox(height: 16),
                        Text(_robotWarning()!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: kOrange, fontSize: 12)),
                      ],
                      if (c.zones.isNotEmpty) ...[
                        const SizedBox(height: 24),
                        KeyedSubtree(key: _zonasKey, child: ZonesSection(zones: c.zones, busy: c.actionBusy, names: c.sensorNames, highlight: _zonaResaltada, onArm: _confirmZone)),
                      ],
                      const SizedBox(height: 24),
                      Center(
                        child: TextButton.icon(
                          onPressed: (c.loading || c.actionBusy) ? null : c.refresh,
                          icon: Icon(Icons.refresh_rounded,
                              size: 16, color: subtextColor),
                          label: Text('Actualizar estado',
                              style: TextStyle(color: subtextColor, fontSize: 12)),
                        ),
                      ),
                    ],
                  ),
                ),
    );
  }
}

class _ArmModesRow extends StatelessWidget {
  final AlarmController controller;
  final void Function(String action, String label, Color color, IconData icon) onConfirm;

  const _ArmModesRow({required this.controller, required this.onConfirm});

  @override
  Widget build(BuildContext context) {
    final modes = [
      ('arm_home',     'Armar (Casa)',     kOrange, Icons.home_rounded),
      ('arm_night',    'Armar (Noche)',    kPurple, Icons.bedtime_rounded),
      ('arm_vacation', 'Armar (Vac.)',     kBlue,   Icons.flight_rounded),
    ];

    return Row(children: [
      for (final m in modes) ...[
        if (m != modes.first) const SizedBox(width: 10),
        Expanded(child: _ArmModeChip(
          label: m.$2,
          icon: m.$4,
          color: m.$3,
          busy: controller.actionBusy,
          onTap: () => onConfirm(m.$1, m.$2, m.$3, m.$4),
        )),
      ],
    ]);
  }
}

class _ArmModeChip extends StatelessWidget {
  final String  label;
  final IconData icon;
  final Color   color;
  final bool    busy, active;
  final VoidCallback onTap;

  const _ArmModeChip({
    required this.label,
    required this.icon,
    required this.color,
    required this.busy,
    required this.onTap,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return GestureDetector(
      onTap: busy ? null : onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
        decoration: BoxDecoration(
          color: color.withValues(alpha: active ? 0.25 : 0.08),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
              color: active ? color : color.withValues(alpha: 0.3), width: active ? 2 : 1),
        ),
        child: Column(children: [
          Icon(icon, color: color, size: 22),
          const SizedBox(height: 4),
          Text(label,
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: isDark ? kText : const Color(0xFF0f172a),
                  fontSize: 10,
                  fontWeight: FontWeight.w600)),
        ]),
      ),
    );
  }
}
