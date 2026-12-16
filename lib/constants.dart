// Versión 2026.12.4
import 'package:material_ui/material_ui.dart';
import 'models.dart';

// ─── Constantes de configuración ─────────────────────────────
// Versión 2026.11.12
const kTimeoutSeconds = 5;   // Timeout REST por defecto
const kTimeoutMin     = 1;   // Límites del timeout configurable
const kTimeoutMax     = 60;
const kPollSeconds    = 15;  // Sondeo REST sin WebSocket
const kPollWsSeconds  = 30;  // Sondeo REST con WebSocket conectado
const kMaxRetries     = 3;
const kWsConnectTimeoutSeconds = 10;           // Timeout de conexión WebSocket
const kOpenSensorsDisarmedMinutes = 5;          // Tras un armado fallido, el aviso de sensores abiertos se oculta pasado este tiempo
const kWsPingSeconds   = 30;                   // Latido para detectar sockets colgados
const kSensorNameRetryMinutes = 5;             // Reintento de nombres de sensores que fallaron
const kWsBackoff      = [1, 2, 4, 8, 15, 30];  // Esperas de reconexión (s)
const kLabelRefreshSeconds = 5;                // Refresco de la etiqueta "Hace Xs"
const kHistoryMaxSize = 100;                   // Entradas máximas del historial
const kNotifChannelId   = 'ha_alarm_channel';
const kNotifChannelName = 'Alarma Casa HA';
const kBackupVersion    = '1.2';
const kFcmEvent         = 'ha_alarma_registrar_token'; // evento HA que registra el token FCM

// ─── Zonas de Alarmo (informativas) ───────────────────────────
const kZonaPerimetro = 'alarm_control_panel.perimetro';
const kZonaAbajo     = 'alarm_control_panel.planta_baja';
const kZonaArriba    = 'alarm_control_panel.planta_alta';

const kZones = [
  ZoneDef(entityId: kZonaPerimetro,
      label: 'Perímetro', short: 'Per', icon: Icons.shield_rounded),
  ZoneDef(entityId: kZonaAbajo,
      label: 'Planta baja', short: 'PB', icon: Icons.door_front_door_rounded,
      autoFlagEntity: 'input_boolean.robots_alarma_desarmada_auto_planta_baja'),
  ZoneDef(entityId: kZonaArriba,
      label: 'Planta alta', short: 'PA', icon: Icons.bed_rounded,
      autoFlagEntity: 'input_boolean.robots_alarma_desarmada_auto_planta_alta'),
];

// ─── Botones de armado y desarmado ────────────────────────────
// El primero de cada lista es el total (también lo usan los botones del widget)
const kArmOptions = [
  ZoneOption(label: 'Completo', title: 'Armado completo', icon: Icons.lock_rounded,
      zones: [kZonaPerimetro, kZonaAbajo, kZonaArriba]),
  ZoneOption(label: 'Sin arriba', title: 'Armar sin la planta de arriba',
      icon: Icons.door_front_door_rounded, zones: [kZonaPerimetro, kZonaAbajo]),
  ZoneOption(label: 'Sin abajo', title: 'Armar sin la planta de abajo',
      icon: Icons.bed_rounded, zones: [kZonaPerimetro, kZonaArriba]),
  ZoneOption(label: 'Sin las dos', title: 'Armar sin las dos plantas (solo perímetro)',
      icon: Icons.shield_rounded, zones: [kZonaPerimetro]),
];
const kDisarmOptions = [
  ZoneOption(label: 'Total', title: 'Desarmado total', icon: Icons.lock_open_rounded,
      zones: [kZonaPerimetro, kZonaAbajo, kZonaArriba]),
  ZoneOption(label: 'Arriba', title: 'Desarmar la planta de arriba',
      icon: Icons.bed_rounded, zones: [kZonaArriba]),
  ZoneOption(label: 'Abajo', title: 'Desarmar la planta de abajo',
      icon: Icons.door_front_door_rounded, zones: [kZonaAbajo]),
  ZoneOption(label: 'Las dos', title: 'Desarmar las dos plantas',
      icon: Icons.home_rounded, zones: [kZonaAbajo, kZonaArriba]),
];

// ─── Colores ──────────────────────────────────────────────────
const kBg      = Color(0xFF0f172a);
const kSurface = Color(0xFF1e293b);
const kGreen   = Color(0xFF22c55e);
const kRed     = Color(0xFFef4444);
const kYellow  = Color(0xFFfacc15);
const kBlue    = Color(0xFF3b82f6);
const kOrange  = Color(0xFFf97316);
const kText    = Color(0xFFf1f5f9);
const kSubtext = Color(0xFF94a3b8);
const kPurple  = Color(0xFFa855f7);

// ─── Info de cada estado ──────────────────────────────────────
const stateInfo = {
  AlarmState.disarmed:   {'label': 'Desarmada',     'color': kGreen,   'icon': Icons.lock_open_rounded},
  AlarmState.armedAway:  {'label': 'Armada',         'color': kRed,     'icon': Icons.lock_rounded},
  AlarmState.armedHome:  {'label': 'Armada (Casa)',  'color': kOrange,  'icon': Icons.home_rounded},
  AlarmState.armedNight: {'label': 'Armada (Noche)', 'color': kPurple,  'icon': Icons.bedtime_rounded},
  AlarmState.armedCustomBypass: {'label': 'Armada (Vacaciones)', 'color': kBlue, 'icon': Icons.flight_rounded},
  AlarmState.arming:     {'label': 'Armando...',     'color': kOrange,  'icon': Icons.lock_clock_outlined},
  AlarmState.pending:    {'label': 'Entrada...',     'color': kYellow,  'icon': Icons.timer_outlined},
  AlarmState.triggered:  {'label': '¡ALARMA!',       'color': kRed,     'icon': Icons.warning_rounded},
  AlarmState.unknown:    {'label': 'Sin conexión',   'color': kSubtext, 'icon': Icons.help_outline_rounded},
};
