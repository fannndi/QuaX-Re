import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quax/client/x_web_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _homeHtml =
    '<link rel="modulepreload" href="https://abs.twimg.com/x-web/x-web/'
    'entry-client-logged-out-c485892a5085c.js">';
const _entryJs = r'''
import "./assets/startup-dynamic-ca67ced801e31.js";
''';
const _dynamicJs = r'''
const _A=()=>R(()=>import("./cd1b500f8e9b7.js")),
vA=()=>R(()=>import("./de475733c-cf821fa775272.js"));
const route=j(`/home?custom_timeline=1`)({
  path:`/home?custom_timeline=1`,
  component:b(vA,`component`),
  errorComponent:b(_A,`errorComponent`)
});
''';
const _liveHomeTimelineId = 'liveHomeTimeline1234';
const _liveLatestId = 'liveLatest123456789';
const _chunkJs = '''
const op1=function(d,t,n){return{params:{id:`$_liveHomeTimelineId`,metadata:{},name:`HomeTimeline`,operationKind:`query`,text:null,providedVariables:{pvA:co,pvB:ic}}}};
const op2=function(e,t,n){return{params:{id:`$_liveLatestId`,metadata:{},name:`HomeLatestTimelineQuery`,operationKind:`query`,text:null,providedVariables:{pvA:co,pvB:ic}}}};
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('XWebController bundle parsing', () {
    test('Should extract the absolute entry script url from home html', () {
      expect(
        XWebController.parseEntryScriptUrl(_homeHtml),
        'https://abs.twimg.com/x-web/x-web/entry-client-logged-out-c485892a5085c.js',
        reason: 'Homes served without inline script tags still point at the entry bundle',
      );
    });

    test('Should resolve entry-relative module urls', () {
      final entryUri = Uri.parse(
        'https://abs.twimg.com/x-web/x-web/entry-client-logged-out-c485892a5085c.js',
      );
      final dynamicUrl = XWebController.parseStartupDynamicUrl(
        _entryJs,
        entryUri,
      );
      final chunkUrl = XWebController.parseHomeChunkUrl(
        _dynamicJs,
        Uri.parse(dynamicUrl!),
      );

      expect(
        dynamicUrl,
        'https://abs.twimg.com/x-web/x-web/assets/startup-dynamic-ca67ced801e31.js',
        reason: 'Entry imports resolve under the x-web assets directory',
      );
      expect(
        chunkUrl,
        'https://abs.twimg.com/x-web/x-web/assets/de475733c-cf821fa775272.js',
        reason: 'The /home route component must resolve to its lazy home chunk',
      );
    });

    test('Should parse persisted query ids and provided-variable keys', () {
      final definitions = XWebController.parseOperationDefinitions(_chunkJs);

      expect(
        definitions['HomeTimeline']!.queryId,
        _liveHomeTimelineId,
        reason: 'The Relay params id is the live queryId',
      );
      expect(
        definitions['HomeLatestTimelineQuery']!.queryId,
        _liveLatestId,
        reason: 'Both managed home operations are discovered from the home chunk',
      );
      expect(
        definitions['HomeTimeline']!.providedVariableKeys,
        ['pvA', 'pvB'],
        reason: 'Every Relay provided-variable key must be sent in variables',
      );
    });
  });

  group('XWebController refresh and persistence', () {
    late List<Uri> requested;

    XWebController controllerWithFixture({int status = 200}) {
      requested = [];
      return XWebController(
        fetcher: (uri) async {
          requested.add(uri);
          if (status != 200) {
            return (statusCode: status, body: '');
          }
          final path = uri.toString();
          if (path == 'https://x.com/home') {
            return (statusCode: 200, body: _homeHtml);
          }
          if (path.endsWith('.js') && path.contains('entry-client')) {
            return (statusCode: 200, body: _entryJs);
          }
          if (path.contains('startup-dynamic')) {
            return (statusCode: 200, body: _dynamicJs);
          }
          return (statusCode: 200, body: _chunkJs);
        },
      );
    }

    test('Should apply live ids and persist them for the next launch', () async {
      SharedPreferences.setMockInitialValues({});
      final controller = controllerWithFixture();
      final before = controller.endpoints['HomeTimeline']!.queryId;

      final changed = await controller.refreshNow(force: true);

      expect(changed, isTrue, reason: 'A rotated home chunk must report change');
      expect(
        controller.endpoints['HomeTimeline']!.queryId,
        _liveHomeTimelineId,
        reason: 'For You must switch to the discovered queryId immediately',
      );
      expect(
        controller.endpoints['HomeLatestTimeline']!.queryId,
        _liveLatestId,
        reason: 'Following follows the live HomeLatestTimelineQuery id',
      );
      expect(
        controller.endpoints['HomeTimeline']!.queryId,
        isNot(before),
        reason: 'The test fixture must differ from the bundled seed',
      );

      final restored = XWebController();
      await restored.restore();
      expect(
        restored.endpoints['HomeTimeline']!.queryId,
        _liveHomeTimelineId,
        reason: 'Persisted overrides must be active before the next feed mounts',
      );
      expect(
        restored.homeProvidedVariables().keys,
        ['pvA', 'pvB'],
        reason: 'The discovered provider-variable contract is restored too',
      );
    });

    test('Should keep the last known-good ids when the live fetch fails', () async {
      SharedPreferences.setMockInitialValues({});
      final controller = controllerWithFixture(status: 404);

      final changed = await controller.refreshNow(force: true);

      expect(changed, isFalse, reason: 'A failed refresh must be non-fatal');
      expect(
        controller.endpoints['HomeTimeline']!.queryId,
        defaultGraphQlEndpoints['HomeTimeline']!.queryId,
        reason: 'A failed fetch leaves the bundled seed untouched',
      );
      expect(
        controller.homeProvidedVariables(),
        XWebController.defaultHomeProvidedVariables,
        reason: 'The curated provider flags stay active until a bundle is read',
      );
    });

    test('Should skip network work when the persisted check is fresh', () async {
      SharedPreferences.setMockInitialValues({});
      final controller = controllerWithFixture();
      await controller.refreshNow(force: true);
      final callsAfterRefresh = requested.length;

      final due = await controller.refreshIfDue();

      expect(due, isFalse, reason: 'A check younger than 12 hours is not due');
      expect(
        requested.length,
        callsAfterRefresh,
        reason: 'A fresh check must not touch the network again',
      );
    });

    test('Should persist checkedAt and override ids as json', () async {
      SharedPreferences.setMockInitialValues({});
      final controller = controllerWithFixture();
      await controller.refreshNow(force: true);
      final prefs = await SharedPreferences.getInstance();

      final stored = jsonDecode(prefs.getString('xweb.controller.v1')!)
          as Map<String, dynamic>;

      expect(
        stored['checkedAt'],
        isA<int>(),
        reason: 'checkedAt drives the 12-hour freshness throttle',
      );
      expect(
        (stored['queryIds'] as Map)['HomeTimeline'],
        _liveHomeTimelineId,
        reason: 'Overrides are stored under the registry key, not the operation',
      );
    });
  });
}
