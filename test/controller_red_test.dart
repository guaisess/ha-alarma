// Versión 2026.12.4
// Pruebas del controlador con un Home Assistant simulado: órdenes, errores y orden de llegada
import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ha_alarm/constants.dart';
import 'package:ha_alarm/controller.dart';
import 'package:ha_alarm/models.dart';
import 'package:ha_alarm/services.dart';

const _maestra = 'alarm_control_panel.alarmo';
const _config  = Config(url: 'https://ha.example', token: 't', entityId: _maestra, code: '1234');

Map<String, dynamic> _est(String estado) => {'state': estado, 'attributes': <String, dynamic>{}};
http.Response _ok(String estado) => http.Response(jsonEncode(_est(estado)), 200);

/// Ejecuta `prueba` con un controlador cuyas peticiones responde `servidor`
Future<void> _con(Future<http.Response> Function(http.Request) servidor,
        Future<void> Function(AlarmController) prueba) =>
    http.runWithClient(() async {
      final c = AlarmController()..setConfigForTest(_config);
      await prueba(c);
      await Future.delayed(const Duration(milliseconds: 50)); // lecturas aún en vuelo
      c.dispose();
    }, () => MockClient(servidor));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(
        const MethodChannel('es.fernandezbadia.alarmacasa/widget'), (_) async => null);
    m.setMockMethodCallHandler(const MethodChannel('vibration'), (_) async => false);
  });

  test('una respuesta REST lenta no tapa un aviso posterior del WebSocket', () async {
    final puerta = Completer<void>();
    await _con((r) async {
      if (!r.url.path.endsWith(_maestra)) await puerta.future;
      return _ok('armed_away');
    }, (c) async {
      c.onWsEntityForTest(kZonaPerimetro, _est('armed_away'));
      await c.refresh();
      c.onWsEntityForTest(kZonaPerimetro, _est('triggered'));
      puerta.complete();
      await Future.delayed(const Duration(milliseconds: 50));
      expect(c.zones.firstWhere((z) => z.def.entityId == kZonaPerimetro).state,
          AlarmState.triggered);
      expect(c.zones.length, kZones.length); // el resto sí se actualiza
    });
  });

  test('desarmar una zona envía la orden y comprueba el resultado', () async {
    final estados = {_maestra: 'disarmed', kZonaArriba: 'armed_away'};
    final ordenes = <Map<String, dynamic>>[];
    await _con((r) async {
      if (r.method == 'POST') {
        ordenes.add(jsonDecode(r.body) as Map<String, dynamic>);
        expect(r.url.path, endsWith('alarm_disarm'));
        estados[kZonaArriba] = 'disarmed';
        return http.Response('[]', 200);
      }
      return _ok(estados[r.url.pathSegments.last] ?? 'disarmed');
    }, (c) async {
      c.onWsEntityForTest(kZonaArriba, _est('armed_away'));
      await c.applyZones([kZonaArriba], arm: false);
      expect(ordenes, [{'entity_id': [kZonaArriba], 'code': '1234'}]);
    });
  });

  test('si HA acepta la orden pero la zona no cambia, avisa del fallo', () async {
    await _con((r) async => r.method == 'POST' ? http.Response('[]', 200) : _ok('armed_away'),
        (c) async {
      c.onWsEntityForTest(kZonaArriba, _est('armed_away'));
      await expectLater(c.applyZones([kZonaArriba], arm: false),
          throwsA(isA<StateError>().having((e) => e.message, 'mensaje', contains('revisa el código'))));
    });
  });

  test('si no se puede leer la zona tras la orden, no culpa al código', () async {
    await _con((r) async => r.method == 'POST' || r.url.path.endsWith(_maestra)
        ? _ok('disarmed') : http.Response('', 503), (c) async {
      c.onWsEntityForTest(kZonaArriba, _est('armed_away'));
      await expectLater(c.applyZones([kZonaArriba], arm: false),
          throwsA(isA<StateError>().having((e) => e.message, 'mensaje', contains('no se pudo comprobar'))));
    });
  });

  // Servidor con la alarma general y las tres zonas; una orden a la general las cambia todas
  Future<List<(String, Map<String, dynamic>)>> total({required bool arm, required String general,
      required Map<String, String> zonas}) async {
    final estados = {_maestra: general, ...zonas};
    final ordenes = <(String, Map<String, dynamic>)>[];
    await _con((r) async {
      if (r.method != 'POST') return _ok(estados[r.url.pathSegments.last] ?? 'off');
      final cuerpo = jsonDecode(r.body) as Map<String, dynamic>;
      ordenes.add((r.url.pathSegments.last, cuerpo));
      final destino = cuerpo['entity_id'];
      for (final id in destino == _maestra ? estados.keys.toList() : (destino as List).cast<String>()) {
        estados[id] = arm ? 'arming' : 'disarmed';
      }
      return http.Response('[]', 200);
    }, (c) async {
      c.setStateForTest(AlarmStateData(state: parseState(general), lastChanged: DateTime.now()));
      zonas.forEach((id, s) => c.onWsEntityForTest(id, _est(s)));
      await c.applyZones([for (final z in kZones) z.entityId], arm: arm);
    });
    return ordenes;
  }
  Map<String, String> todas(String s) => {for (final z in kZones) z.entityId: s};

  test('armado completo: una orden a la alarma general, con el código', () async {
    expect((await total(arm: true, general: 'disarmed', zonas: todas('disarmed'))).toString(),
        [('alarm_arm_away', {'entity_id': _maestra, 'code': '1234'})].toString());
  });

  test('armado completo con la general desfasada: solo las zonas que faltan', () async {
    expect((await total(arm: true, general: 'armed_away',
            zonas: {...todas('armed_away'), kZonaArriba: 'disarmed'})).toString(),
        [('alarm_arm_away', {'entity_id': [kZonaArriba], 'code': '1234'})].toString());
  });

  test('desarmado total: una orden a la alarma general', () async {
    expect((await total(arm: false, general: 'armed_away', zonas: todas('armed_away'))).toString(),
        [('alarm_disarm', {'entity_id': _maestra, 'code': '1234'})].toString());
  });

  test('desarmado total con la general ya desarmada: desarma las zonas armadas', () async {
    expect((await total(arm: false, general: 'disarmed',
            zonas: {...todas('disarmed'), kZonaAbajo: 'armed_away'})).toString(),
        [('alarm_disarm', {'entity_id': [kZonaAbajo], 'code': '1234'})].toString());
  });

  test('un timeout de 0 se trata como 1 segundo', () async {
    await http.runWithClient(() async {
      const cero = Config(url: 'https://x', token: 't', entityId: 'e', code: '', timeoutSeconds: 0);
      expect((await HaService(cero).getState()).state, AlarmState.disarmed);
    }, () => MockClient((_) async {
      await Future.delayed(const Duration(milliseconds: 50));
      return _ok('disarmed');
    }));
  });

  test('un 401 avisa del token sin reintentar y conserva el último estado', () async {
    var peticiones = 0;
    await _con((r) async { peticiones++; return http.Response('', 401); }, (c) async {
      c.setStateForTest(AlarmStateData(state: AlarmState.armedAway, lastChanged: DateTime.now()));
      await c.refresh();
      expect(c.error, 'Token no válido');
      expect(peticiones, 1);
      expect(c.stateData!.state, AlarmState.armedAway);
    });
  });

  test('la caché devuelve el estado y cuándo se leyó', () async {
    await StateCache.save(AlarmStateData(state: AlarmState.armedNight, lastChanged: DateTime(2026)));
    final (datos, leido) = (await StateCache.load())!;
    expect(datos.state, AlarmState.armedNight);
    expect(DateTime.now().difference(leido!).inSeconds, lessThan(5));
  });
}
