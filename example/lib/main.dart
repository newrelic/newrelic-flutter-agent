/*
 * Copyright (c) 2022-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:graphql_flutter/graphql_flutter.dart';
import 'package:newrelic_mobile/loglevel.dart';
import 'package:newrelic_mobile/metricunit.dart';
import 'package:newrelic_mobile/config.dart';
import 'package:newrelic_mobile/network_failure.dart';
import 'package:newrelic_mobile/newrelic_mobile.dart';
import 'package:newrelic_mobile/newrelic_navigation_observer.dart';
import 'package:newrelic_mobile/session_replay.dart';
import 'package:newrelic_mobile/utils/platform_manager.dart';
import 'package:http/http.dart' as http;
import 'package:socket_io_client/socket_io_client.dart' as socket_io;

// Conditional imports for platform-specific functionality
import 'dart:io' if (dart.library.js_interop) 'io_stub.dart';
import 'dart:isolate' if (dart.library.js_interop) 'isolate_stub.dart';

/// TEST-ONLY (2026-10-01): matches NewrelicMobilePlugin.srGraftPoC on iOS.
const bool kSrGraftPoC = false;

const String readCounters = """
   query (\$id: Int) { # Define which variables will be used in the query (id)
  Media (id: \$id, type: ANIME) { # Insert our variables into the query arguments (id) (type: ANIME is hard-coded in the query)
    id
    title {
      romaji
      english
      native
    }
  }
}
""";

void main() {
  var appToken = "";

  if (PlatformManager.instance.isAndroid()) {
    appToken = "";
  } else if (PlatformManager.instance.isIOS()) {
    appToken = "";
  }

  Config config = Config(
    accessToken: appToken,
    analyticsEventEnabled: true,
    networkErrorRequestEnabled: true,
    networkRequestEnabled: true,
    crashReportingEnabled: true,
    interactionTracingEnabled: true,
    httpResponseBodyCaptureEnabled: true,
    loggingEnabled: true,
    webViewInstrumentation: true,
    printStatementAsEventsEnabled: true,
    httpInstrumentationEnabled: true,
    distributedTracingEnabled: true,
    logLevel: LogLevel.VERBOSE,
    collectorAddress: "",
    crashCollectorAddress: "",
    newEventSystemEnabled: true,
    fedRampEnabled: false,
    // Session replay masking — demo config: baseline VISIBLE (custom mode, type
    // globals off) so the selective NRMaskedRegion / NRBlock redaction below is
    // easy to see in the viewer. Production defaults are privacy-on.
    sessionReplayMaskingMode: SessionReplayMaskingMode.custom,
    maskApplicationText: false,
    maskUserInputText: false,
    maskAllImages: false,
  );

  // POC (2026-10-08): native config push + native error buffer.
  NewrelicMobile.instance.debugSrConfigPush = true;
  NewrelicMobile.instance.debugSrNativeErrorBuffer = true;
  NewrelicMobile.instance.start(config, () {
    _testFetch();
    runApp(const MyApp());
    // Native-backed transport now owns SR capture (started by the agent in
    // startAgent → recordSessionReplayEvents). The debug socket streaming is
    // disabled so it doesn't start a competing capture loop.
    // if (kDebugMode) _setupSessionReplayStreaming();
  });
  NewrelicMobile.instance.setMaxEventPoolSize(3000);
  NewrelicMobile.instance.setMaxEventBufferTime(200);
  NewrelicMobile.instance.setMaxOfflineStorageSize(200);
  NewrelicMobile.instance.addHTTPHeadersTrackingFor(["Car", "Music"]);
}

// DEBUG-ONLY: streams rrweb events to the local rrweb-live-streaming server
// for live preview. This wiring lives in the socketio-streaming-dev stash;
// see SESSION_REPLAY_DEV.md. The iOS simulator reaches the host at localhost;
// the Android emulator reaches it at 10.0.2.2.
// ignore: unused_element
void _setupSessionReplayStreaming() {
  final host =
      PlatformManager.instance.isAndroid() ? '10.0.2.2' : 'localhost';
  final socket = socket_io.io(
    'http://$host:3000',
    socket_io.OptionBuilder()
        .setTransports(['websocket'])
        .setQuery({'type': 'recorder'})
        .build(),
  );

  void emit(RrwebEvent event) {
    if (socket.connected) socket.emit('rrweb-event', event.toJson());
  }

  // Start capture ONLY after the socket connects, so the one-time
  // Meta + FullSnapshot base isn't dropped before the transport is ready.
  // Restarting on each (re)connect resets the FrameProcessor, so a fresh
  // base snapshot is always sent before any incremental.
  socket.onConnect((_) {
    debugPrint('[SessionReplay] socket connected');
    socket.emit('recorder-start');
    SessionReplay.startSessionReplay(onEvent: emit);
    SessionReplay.startTouchCapture(onEvent: emit);
  });
  socket.onConnectError(
      (err) => debugPrint('[SessionReplay] connect error: $err'));
  socket.onDisconnect((_) {
    debugPrint('[SessionReplay] socket disconnected');
    SessionReplay.stopSessionReplay();
  });
}

Future<void> _testFetch() async {
  final response = await http.get(Uri.parse('https://api.github.com'));
  print(response.body);
}

/// The main app.
class MyApp extends StatelessWidget {
  /// Creates an [App].
  const MyApp({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorObservers: [NewRelicNavigationObserver()],
      routes: {
        'pageone': (context) => const Page1Screen(),
        'pagetwo': (context) => Page2Screen(),
        'pagethree': (context) => const Page3Screen(),
        'pagefour': (context) => const Page4Screen(),
        'replaydemo': (context) => const SessionReplayDemoScreen(),
        'hybridtoggle': (context) => const HybridCaptureToggleDemoScreen(),
        'hybridprobe': (context) => const HybridDetectionProbeScreen(),
        'cddchecks': (context) => const CddChecksScreen(),
        'crashcheck': (context) => const CrashCheckScreen(),
        'maskkeys': (context) => const MaskKeyCheckScreen(),
        'srchecks': (context) => const SrExtraChecksScreen(),
      },
      theme: ThemeData(
        primarySwatch: Colors.blue,
        visualDensity: VisualDensity.adaptivePlatformDensity,
      ),
      // TEST-ONLY (revert before merge): jump straight to the hybrid
      // capture-toggle PoC screen so it drives its autorun sequence without
      // manual navigation. Normally 'pageone'.
      initialRoute: 'maskkeys',
    );
  }
}

/// The screen of the first page.
class Page1Screen extends StatelessWidget {
  /// Creates a [Page1Screen].
  const Page1Screen({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) => GraphQLProvider(
        client: client,
        child: Scaffold(
          appBar: AppBar(title: const Text("Http Demo")),
          body: SingleChildScrollView(
            child: Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                ElevatedButton(
                    onPressed: () async {
                      debugPrint(null);
                      NewrelicMobile.instance.recordMetric(
                        "Button Clicks",
                        "Test Champ",
                      );
                      NewrelicMobile.instance
                          .recordBreadcrumb("Button Got Pressed on Screen 3");
                      NewrelicMobile.instance.logInfo("testing logs");
                      NewrelicMobile.instance.logDebug("testing logs debug");
                      NewrelicMobile.instance
                          .logWarning("testing logs warning");
                      NewrelicMobile.instance
                          .logVerbose("testing logs verbose");
                      NewrelicMobile.instance
                          .log(LogLevel.ERROR, "testing logs");
                      NewrelicMobile.instance.logInfo("testing logs");
                      NewrelicMobile.instance.logInfo("testing logs");

                      // NewrelicMobile.instance.crashNow();

                      var map = {};
                      map["test12"] = "value";
                      map["test23"] = "value1";
                      map["logLevel"] = "INFO";
                      map["message"] = "testing logs with attributes";

                      NewrelicMobile.instance
                          .logAttributes(map.cast<String, dynamic>());

                      NewrelicMobile.instance
                          .logAll(Exception("This is an exception"), {
                        "BreadNumValue": 12.3,
                        "BreadStrValue": "FlutterBread",
                        "BreadBoolValue": true,
                        "message": "This is a message with attributes"
                      });

                      NewrelicMobile.instance.logAttributes({
                        "BreadNumValue": 12.3,
                        "BreadStrValue": "FlutterBread",
                        "BreadBoolValue": true,
                        "message": "This is a message with attributes"
                      });

                      if (kDebugMode) {
                        print(await NewrelicMobile.instance.currentSessionId());
                      }
                      // showDialog<String>(
                      //   barrierDismissible: false,
                      //   context: context,
                      //   builder: (BuildContext context) => const PopPopPop(),
                      // );
                      if (kDebugMode) {
                        print(NewrelicMobile.instance.currentSessionId());
                      }
                      NewrelicMobile.instance.incrementAttribute(
                          "FlutterCustomAttrNumber",
                          value: 5.0);
                      // NewrelicMobile.instance.recordMetric("testMetric", "Test Champ",value: 12.0);
                      NewrelicMobile.instance.recordMetric(
                          "testMetric1", "TestChamp12",
                          value: 10,
                          valueUnit: MetricUnit.BYTES,
                          countUnit: MetricUnit.PERCENT);
                    },
                    child: const Text('Test New Static Methods',
                        maxLines: 1, textDirection: TextDirection.ltr)),
                ElevatedButton(
                    onPressed: () async {
                      final client = HttpClient();
                      // Here can be any non-existing URL.
                      final request = await client
                          .postUrl(Uri.parse("https://localhost:8080"));
                      request.headers.set(HttpHeaders.contentTypeHeader,
                          "application/json; charset=UTF-8");
                      request.headers.set("ngrok-skip-browser-warning", 69420);
                      request.write(
                          '{"title": "Foo","body": "Bar", "userId": 99}');

                      final response = await request.close();

                      response.transform(utf8.decoder).listen((contents) {
                        if (kDebugMode) {
                          print(contents);
                        }
                      });
                    },
                    child: const Text('Http call to non-existing URL',
                        maxLines: 1, textDirection: TextDirection.ltr)),
                ElevatedButton(
                    onPressed: () async {
                      final client = HttpClient();
                      final request = await client.postUrl(Uri.parse(
                          "https://8f1d-2600-1006-b003-7627-ca1-491c-9b0-25ff.ngrok.io/notice_error"));
                      request.headers.set(HttpHeaders.contentTypeHeader,
                          "application/json; charset=UTF-8");
                      request.headers.set("Car", "Honda");
                      request.headers.set("ngrok-skip-browser-warning", 69420);
                      request.write(
                          '{"title": "Foo","body": "Bar", "userId": 99}');

                      final response = await request.close();

                      response.transform(utf8.decoder).listen((contents) {
                        if (kDebugMode) {
                          print(contents);
                        }
                      });
                    },
                    child: const Text('Http Default Client',
                        maxLines: 1, textDirection: TextDirection.ltr)),
                ElevatedButton(
                    onPressed: () async {
                      // final client = HttpClient();
                      // var uri = Uri.parse("https://reactnative.dev/movies.json");
                      var response = await http.get(Uri.parse(
                          "https://www.talabat.com/restaurantapi/v1/vendors/725706/fees"));
                      // request.followRedirects = false;

                      // var url = Uri.parse(
                      //     'http://graph.facebook.com/');
                      // var response = await http.get(url);
                      // print('Response status: ${await response.stream.bytesToString()}');
                      if (kDebugMode) {
                        print('Response body: ${response.statusCode}');
                      }
                    },
                    child: const Text('Http Library ',
                        maxLines: 1, textDirection: TextDirection.ltr)),
                ElevatedButton(
                    onPressed: () async {
                      try {
                        var dio = Dio();
                        dio.options.headers['Car'] = 'Toyota';
                        dio.options.followRedirects = false;
                        var response =
                            await dio.get('http://graph.facebook.com/');
                        if (kDebugMode) {
                          print(response);
                        }
                      } catch (e) {
                        if (kDebugMode) {
                          print(e);
                        }
                      }
                    },
                    child: const Text('Http Dio Library ',
                        maxLines: 1, textDirection: TextDirection.ltr)),
                ElevatedButton(
                    onPressed: () async {
                      try {
                        var dio = Dio();
                        var response = await dio
                            .get('https://reactnative.dev/movies.json');
                        if (kDebugMode) {
                          print(response);
                        }
                      } catch (e) {
                        if (kDebugMode) {
                          print(e);
                        }
                      }
                    },
                    child: const Text('OOM Issue Library ',
                        maxLines: 1, textDirection: TextDirection.ltr)),
                ElevatedButton(
                    onPressed: () async {
                      NewrelicMobile.instance.noticeNetworkFailure(
                          "https://cb6b02be-a319-4de5-a3b1-361de2564493.mock.pstmn.io/searchpage",
                          "GET",
                          1000,
                          2000,
                          NetworkFailure.dnsLookupFailed);
                    },
                    child: const Text('NetWork Failure',
                        maxLines: 1, textDirection: TextDirection.ltr)),
                ElevatedButton(
                    onPressed: () async {
                      try {
                        var dio = Dio();
                        var response = await dio.post(
                            'https://reqres.in/api/register',
                            data: "{ 'email': 'sydney@fife'}");
                        if (kDebugMode) {
                          print(response.data);
                        }
                      } catch (e) {
                        if (kDebugMode) {
                          print(e);
                        }
                      }
                    },
                    child: const Text('Http Dio Post Library ',
                        maxLines: 1, textDirection: TextDirection.ltr)),
                Query(
                    options: QueryOptions(document: gql(readCounters)),
                    builder: (result, {fetchMore, refetch}) {
                      if (kDebugMode) {
                        print(result.data.toString());
                      }
                      // If stements here to check handle different states;
                      if (result.isLoading) {
                        return const Center(
                          child: CircularProgressIndicator(),
                        );
                      }
                      return Text(result.data.toString());
                    }),
                Image.network('https://picsum.photos/250?image=9',
                    width: 250, height: 250, fit: BoxFit.cover),
                ElevatedButton(
                  onPressed: () async {
                    var id = await NewrelicMobile.instance
                        .startInteraction("Going to Page 2");
                    Future.delayed(const Duration(milliseconds: 100), () {
                      Navigator.pushNamed(context, 'pagetwo',
                          arguments: {'id': id});
                    });
                  },
                  child: const Text('Go to page 2'),
                ),
                ElevatedButton(
                  onPressed: () =>
                      Navigator.pushNamed(context, 'replaydemo'),
                  child: const Text('Session Replay Demo'),
                ),
                ElevatedButton(
                  onPressed: () =>
                      Navigator.pushNamed(context, 'hybridtoggle'),
                  child: const Text('Hybrid Capture-Toggle PoC'),
                ),
              ],
            ),
          )),
        ),
      );
}

/// A screen with dynamic content (counter, toggle, scrollable list,
/// navigation) so session replay's incremental diffs exercise real activity:
/// text mutations, add/remove, reorder, and scroll-driven list recycling.
class SessionReplayDemoScreen extends StatefulWidget {
  const SessionReplayDemoScreen({Key? key}) : super(key: key);

  @override
  State<SessionReplayDemoScreen> createState() =>
      _SessionReplayDemoScreenState();
}

class _SessionReplayDemoScreenState extends State<SessionReplayDemoScreen> {
  int _counter = 0;
  bool _showBanner = false;
  final List<String> _items =
      List.generate(8, (i) => 'Item #${i + 1}');

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Session Replay Demo')),
      body: Column(
        children: [
          // Counter — taps mutate a single text node (TextRecord).
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Counter: $_counter',
                    style: const TextStyle(fontSize: 20)),
                ElevatedButton(
                  onPressed: () => setState(() => _counter++),
                  child: const Text('Increment'),
                ),
              ],
            ),
          ),
          // Privacy demo — baseline is visible; only the wrapped widgets are
          // redacted, so the masking primitives are obvious in the viewer.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Visible heading (not masked)',
                    style: TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 6),
                // NRMaskedRegion → text renders as '*'×len, layout preserved.
                const NRMaskedRegion(
                  child: Text('Masked: card 4111 1111 1111 1111'),
                ),
                const SizedBox(height: 6),
                // NRBlock → entire subtree becomes an opaque black box.
                NRBlock(
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    color: Colors.teal.shade100,
                    child: const Text('Blocked card — whole subtree hidden'),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          // Toggle — adds/removes a widget subtree (add/remove records).
          SwitchListTile(
            title: const Text('Show banner'),
            value: _showBanner,
            onChanged: (v) => setState(() => _showBanner = v),
          ),
          if (_showBanner)
            Container(
              width: double.infinity,
              color: Colors.amber.shade200,
              padding: const EdgeInsets.all(12),
              child: const Text('👋 A banner appeared — node added!'),
            ),
          // Reorder — shuffles list order (reorder / move records).
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                ElevatedButton(
                  onPressed: () => setState(() => _items.shuffle()),
                  child: const Text('Shuffle list'),
                ),
                const SizedBox(width: 12),
                ElevatedButton(
                  onPressed: () => setState(
                      () => _items.add('Item #${_items.length + 1}')),
                  child: const Text('Add item'),
                ),
              ],
            ),
          ),
          const Divider(),
          // Scrollable list — scrolling drives sliver child recycling.
          Expanded(
            child: ListView.builder(
              itemCount: _items.length,
              itemBuilder: (context, i) => ListTile(
                leading: CircleAvatar(child: Text('${i + 1}')),
                title: Text(_items[i]),
                subtitle: Text('tap count echoes counter: $_counter'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The screen of the second page.
//ignore: must_be_immutable
class Page2Screen extends StatelessWidget {
  /// Creates a [Page2Screen].

  dynamic interActionId;

  Page2Screen({Key? key, this.interActionId}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final args = ModalRoute.of(context)!.settings.arguments as Map;

    NewrelicMobile.instance.endInteraction(args['id']);

    return Scaffold(
      appBar: AppBar(title: const Text("Error Demo")),
      body: SingleChildScrollView(
        child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            ElevatedButton(
              onPressed: () {
                bar();
              },
              child: const Text('Async Error'),
            ),
            ElevatedButton(
              onPressed: () {
                foo();
              },
              child: const Text('Record Error with Attributes'),
            ),
            ElevatedButton(
              onPressed: () {
                throw StateError("State Error");
              },
              child: const Text('State Error'),
            ),
            const Row(
              children: [
                Expanded(
                  child: Text(
                    "ErrorErrorErrorErrorErrorErrorErrorErrorErrorErrorErrorErrorErrorErrorErrorErrorErrorErrorErrorErrorErrorError",
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                )
              ],
            ),
            ElevatedButton(
              onPressed: () {
                if (kDebugMode) {
                  print("test");
                }
                debugPrint("test");
                throw TypeError();
              },
              child: const Text('NullThrownError'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pushNamed(context, 'pagethree'),
              child: const Text('Go to home page'),
            ),
            ElevatedButton(
              onPressed: SessionReplay.dumpCurrentFrame,
              child: const Text('Dump Session Replay Frame'),
            ),
            ElevatedButton(
              onPressed: SessionReplay.dumpCurrentFrameAsRrweb,
              child: const Text('Dump rrweb JSON'),
            ),
            ElevatedButton(
              onPressed: SessionReplay.dumpCurrentFrameAsRrwebEvents,
              child: const Text('Dump rrweb events array'),
            ),
            ElevatedButton(
              onPressed: SessionReplay.dumpCurrentFrameTimings,
              child: const Text('Dump frame timings'),
            ),
          ],
        ),
      )),
    );
  }

  Future<void> foo() async {
    var bar = {};
    try {
      throw bar['name'];
    } catch (error) {
      Map<String, dynamic> attributes = {
        "error attribute": "12344",
        "error test attribute": 1234
      };
      NewrelicMobile.instance
          .recordError(error, StackTrace.current, attributes: attributes);
    }
  }

  bar() {
    Future(() {
      throw "asynchronous error";
    });
  }
}

class Page3Screen extends StatelessWidget {
  /// Creates a [Page2Screen].
  const Page3Screen({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text("Page 3")),
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              ElevatedButton(
                onPressed: () {
                  for (var i = 0; i < 100; i++) {
                    NewrelicMobile.instance.recordCustomEvent(
                        "Test Custom Event",
                        eventName: "User Purchase",
                        eventAttributes: {
                          "item1": "Clothes",
                          "price": 34.00,
                          "loop test": i
                        });
                  }
                },
                child: const Text('Record Custom Event'),
              ),
              ElevatedButton(
                onPressed: () => NewrelicMobile.instance
                    .recordBreadcrumb("Button Got Pressed on Screen 3"),
                child: const Text('Record BreadCrumb Event'),
              ),
              ElevatedButton(
                onPressed: () async {
                  var id = await NewrelicMobile.instance
                      .startInteraction("Getting Data from Service");
                  try {
                    var dio = Dio();
                    var response =
                        await dio.get('https://reqres.in/api/users?delay=15');
                    if (kDebugMode) {
                      print(response);
                    }
                    NewrelicMobile.instance.endInteraction(id);
                  } catch (e) {
                    if (kDebugMode) {
                      print(e);
                    }
                  }
                },
                child: const Text('Interaction Example'),
              ),
              ElevatedButton(
                onPressed: () =>
                    Navigator.pushReplacementNamed(context, 'pagefour'),
                child: const Text('Go to Isolate page'),
              ),
            ],
          ),
        ),
      );
}

class Page4Screen extends StatefulWidget {
  /// Creates a [Page2Screen].
  const Page4Screen({Key? key}) : super(key: key);

  @override
  State<Page4Screen> createState() => _Page4ScreenState();
}

class _Page4ScreenState extends State<Page4Screen> {
  Person? person;
  final computeService = ComputeService();
  final spawnService = SpawnService();

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text("Page 3")),
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Text(
                person?.name ?? 'Hello World',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              ElevatedButton(
                onPressed: () async {
                  ReceivePort port = ReceivePort();
                  var errorPort = ReceivePort();
                  errorPort.listen((message) {
                    if (kDebugMode) {
                      print('Error: $message');
                    }
                    NewrelicMobile.instance
                        .recordError(message, StackTrace.current);
                  });
                  await Isolate.spawn(_isolateFunction, port.sendPort,
                      onError: errorPort.sendPort);

                  // computeService.fetchUser().then((value) {
                  //   setState(() {
                  //     person = value;
                  //   });
                  // });
                },
                child: const Text('Isolate Compute Error'),
              ),
              ElevatedButton(
                onPressed: () {
                  spawnService.fetchUser().then((value) {
                    setState(() {
                      person = value;
                    });
                  });
                },
                child: const Text('Isolate Compute Error'),
              ),
              ElevatedButton(
                onPressed: () {
                  NewrelicMobile.instance.shutDown();
                },
                child: const Text('shutDown Agent'),
              )
            ],
          ),
        ),
      );
}

void _isolateFunction(_) {
  throw Exception('Uncaught error in isolate');
}

class ComputeService {
  Future<Person> fetchUser() async {
    String userData = await Api.getUser("Compute");
    return await compute(deserializeJson, userData);
  }

  Person deserializeJson(String data) {
    throw Error();
  }
}

class Person {
  final String name;

  Person(this.name);
}

class Api {
  static Future<String> getUser(String from) =>
      Future.value("{\"name\":\"John Smith ..via $from\"}");
}

class SpawnService {
  Future<Person?> fetchUser() async {
    ReceivePort port = ReceivePort();
    String userData = await Api.getUser("Spawn");
    var isolate = await Isolate.spawn<List<dynamic>>(
        deserializePerson, [port.sendPort, userData]);
    isolate.addErrorListener(port.sendPort);
    return await port.first;
  }

  void deserializePerson(List<dynamic> values) async {
    var dio = Dio();
    var response = await dio.get('https://reqres.in/api/users?delay=15');
    if (kDebugMode) {
      print(response);
    }
    throw Exception("this is isplation error");
  }
}

final HttpLink rickAndMortyHttpLink = HttpLink('https://graphql.anilist.co');
ValueNotifier<GraphQLClient> client = ValueNotifier(
  GraphQLClient(
    link: rickAndMortyHttpLink,
    cache: GraphQLCache(
      store: InMemoryStore(),
    ),
  ),
);

const rickCharacters = '''
 query country(\$code: IN) {
    name
    native
    capital
    emoji
    currency
    languages {
      code
      name
    }
  }
 ''';

class PopPopPop extends StatelessWidget {
  const PopPopPop({super.key});

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
        title: const Text('Here we go...'),
        icon: const Icon(
          Icons.error_outline,
          color: Colors.red,
          size: 18.0,
        ),
        content: const SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Something went wrong but we\'re on it.'),
            ],
          ),
        ),
        actions: <Widget>[
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              TextButton(
                onPressed: () {
                  Navigator.pushNamed(context, 'pagetwo',
                      arguments: {'id': ""});
                },
                child: const Text('OK'),
              ),
            ],
          )
        ]);
  }
}

/// TEST-ONLY (2026-09-29, hybrid-app detection probe — revert before merge):
/// entry point for the second Flutter engine that S4 embeds inside a native
/// screen (Android FlutterFragment / iOS child FlutterViewController).
@pragma('vm:entry-point')
void embeddedMain() => runApp(const _EmbeddedProbeApp());

/// Logs Flutter lifecycle transitions for one engine, tagged by [tag].
class _LifecycleLogger with WidgetsBindingObserver {
  _LifecycleLogger(this.tag);

  final String tag;

  void start() {
    WidgetsBinding.instance.addObserver(this);
    _log('initial ${WidgetsBinding.instance.lifecycleState?.name}');
  }

  void stop() => WidgetsBinding.instance.removeObserver(this);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _log('→ ${state.name}');

  void _log(String what) => debugPrint(
      '[HybridProbe][$tag] lifecycle $what @${DateTime.now().millisecondsSinceEpoch}');
}

class _EmbeddedProbeApp extends StatefulWidget {
  const _EmbeddedProbeApp();

  @override
  State<_EmbeddedProbeApp> createState() => _EmbeddedProbeAppState();
}

class _EmbeddedProbeAppState extends State<_EmbeddedProbeApp> {
  final _lifecycle = _LifecycleLogger('embedded');
  Timer? _timer;
  int _ticks = 0;

  @override
  void initState() {
    super.initState();
    _lifecycle.start();
    // Graft PoC: this engine records itself into its own FlutterView's slot.
    if (kSrGraftPoC) {
      NewrelicMobile.instance.debugStartSessionReplayCaptureInThisEngine();
    }
    _timer = Timer.periodic(
        const Duration(seconds: 1), (_) => setState(() => _ticks++));
  }

  @override
  void dispose() {
    _timer?.cancel();
    _lifecycle.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        home: Scaffold(
          backgroundColor: Colors.amber.shade100,
          body: Center(
            child: Text('Embedded Flutter (2nd engine) tick $_ticks',
                style: const TextStyle(fontSize: 22)),
          ),
        ),
      );
}

/// TEST-ONLY (2026-09-29, hybrid-app detection probe — revert before merge):
/// observes, without toggling any capture, what each side can see in the
/// hybrid scenarios that automatic Option C detection would have to handle.
/// Logs Flutter's lifecycle from Dart (main engine here; the S4 embedded
/// engine logs its own) alongside timestamped scenario markers; the example's
/// native code logs app and view-controller/activity lifecycle. Phase 2: also
/// turns on the plugin's automatic handoff and logs its decisions as [auto].
///   S1 full-screen native screen over Flutter
///   S2 partial native screen (iOS page sheet / Android dialog Activity)
///   S3 PlatformView inside a Flutter screen
///   S4 embedded Flutter (2nd engine) inside a native screen
///   S5 app backgrounded + foregrounded (triggered from the host)
///   S6 app backgrounded while a native screen is showing (host-triggered)
class HybridDetectionProbeScreen extends StatefulWidget {
  const HybridDetectionProbeScreen({Key? key}) : super(key: key);

  @override
  State<HybridDetectionProbeScreen> createState() =>
      _HybridDetectionProbeScreenState();
}

class _HybridDetectionProbeScreenState
    extends State<HybridDetectionProbeScreen> {
  static const _hybridPoc = MethodChannel('hybrid_poc');
  final _lifecycle = _LifecycleLogger('main');
  final List<String> _log = [];
  Timer? _timer;
  int _counter = 0;

  @override
  void initState() {
    super.initState();
    _lifecycle.start();
    // Phase 2: the plugin hands capture to native while a full-screen native
    // screen covers Flutter, driven by this engine's lifecycle. Off for the
    // "native graft" PoC, where native never stops recording.
    if (!kSrGraftPoC) {
      NewrelicMobile.instance
          .debugEnableHybridAutoHandoff(onEvent: (e) => _mark('[auto] $e'));
    } else {
      debugPrint('[HybridProbe] graft PoC: native keeps recording, no handoff');
    }
    // Keep Flutter content changing so the replay shows when it's live.
    _timer = Timer.periodic(
        const Duration(seconds: 1), (_) => setState(() => _counter++));
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoRun());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _lifecycle.stop();
    super.dispose();
  }

  Future<void> _autoRun() async {
    _mark('--- probe starting ---');
    // Let SR capture start before the first scenario.
    await Future<void>.delayed(const Duration(seconds: 8));

    await _nativeScreen('S1 full-screen native', 'full');
    await _nativeScreen('S2 partial native', 'partial');

    _mark('S1-S2 done; S3 PlatformView start');
    unawaited(Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => const _PlatformViewProbePage())));
    await Future<void>.delayed(const Duration(seconds: 6));
    if (mounted) Navigator.of(context).pop();
    _mark('S3 PlatformView end');
    await Future<void>.delayed(const Duration(seconds: 3));

    _mark('S4 embedded Flutter start');
    await _hybridPoc.invokeMethod<bool>('presentEmbeddedFlutter', {'seconds': 15});
    await _hybridPoc.invokeMethod<bool>('waitForNativeScreenDismissed');
    _mark('S4 embedded Flutter end');
    await Future<void>.delayed(const Duration(seconds: 3));

    // S6: the host backgrounds the app while the native screen is showing.
    _mark('S6 native screen + background start');
    await _hybridPoc.invokeMethod<bool>(
        'presentNativeScreen', {'seconds': 14, 'style': 'full'});
    _mark('S6 READY-FOR-BACKGROUND-NATIVE');
    await _hybridPoc.invokeMethod<bool>('waitForNativeScreenDismissed');
    _mark('S6 native screen + background end');
    await Future<void>.delayed(const Duration(seconds: 4));

    // The host sends the app home and relaunches it during this window.
    _mark('S5 READY-FOR-BACKGROUND');
    await Future<void>.delayed(const Duration(seconds: 25));
    _mark('--- probe done ---');
  }

  Future<void> _nativeScreen(String label, String style) async {
    _mark('$label start');
    await _hybridPoc.invokeMethod<bool>(
        'presentNativeScreen', {'seconds': 5, 'style': style});
    await _hybridPoc.invokeMethod<bool>('waitForNativeScreenDismissed');
    _mark('$label end');
    await Future<void>.delayed(const Duration(seconds: 3));
  }

  void _mark(String line) {
    final stamped = '$line @${DateTime.now().millisecondsSinceEpoch}';
    debugPrint('[HybridProbe] $stamped');
    setState(() {
      _log.insert(0, stamped);
      if (_log.length > 40) _log.removeLast();
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Hybrid Detection Probe')),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text('Flutter counter: $_counter',
                  style: const TextStyle(fontSize: 22)),
            ),
            const Divider(),
            Expanded(
              child: ListView.builder(
                itemCount: _log.length,
                itemBuilder: (context, i) => Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                  child: Text(_log[i],
                      style: const TextStyle(
                          fontFamily: 'monospace', fontSize: 12)),
                ),
              ),
            ),
          ],
        ),
      );
}

/// S3: a Flutter screen with a native view embedded as a PlatformView.
class _PlatformViewProbePage extends StatefulWidget {
  const _PlatformViewProbePage();

  @override
  State<_PlatformViewProbePage> createState() => _PlatformViewProbePageState();
}

class _PlatformViewProbePageState extends State<_PlatformViewProbePage> {
  Timer? _timer;
  int _ticks = 0;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(
        const Duration(seconds: 1), (_) => setState(() => _ticks++));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const viewType = 'hybrid_poc_native_view';
    final nativeView = defaultTargetPlatform == TargetPlatform.iOS
        ? const UiKitView(viewType: viewType)
        : const AndroidView(viewType: viewType);
    return Scaffold(
      appBar: AppBar(title: const Text('PlatformView probe')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text('Flutter text above the PlatformView: $_ticks',
                style: const TextStyle(fontSize: 18)),
          ),
          SizedBox(height: 220, child: nativeView),
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Flutter text below the PlatformView'),
          ),
        ],
      ),
    );
  }
}

/// EXPERIMENTAL, test-only PoC screen (2026-09-29) — exercises "Option C" for
/// the hybrid/add-to-app gap: handing capture between Flutter and native
/// mid-session. See SESSION_REPLAY_NATIVE_ROADMAP.md §10.
///
/// Step 1: presents a real native screen (UIKit / Android views, no Flutter —
/// see the example's AppDelegate.swift / NativeScreenActivity.kt) over this
/// Flutter screen. Each handoff: suspend Flutter capture → present native →
/// native capture on (`externalCaptureSource=false`) → native screen closes →
/// native capture off (agent harvests its segment) → resume Flutter capture
/// (fresh Meta + FullSnapshot). Needs the `-v2` agent worktrees, whose
/// `externalCaptureSource` is patched to be bidirectional for this PoC.
class HybridCaptureToggleDemoScreen extends StatefulWidget {
  const HybridCaptureToggleDemoScreen({Key? key}) : super(key: key);

  @override
  State<HybridCaptureToggleDemoScreen> createState() =>
      _HybridCaptureToggleDemoScreenState();
}

class _HybridCaptureToggleDemoScreenState
    extends State<HybridCaptureToggleDemoScreen> {
  int _counter = 0;
  final List<String> _log = [];
  final List<String> _items = List.generate(5, (i) => 'Item #${i + 1}');

  @override
  void initState() {
    super.initState();
    // TEST-ONLY: auto-run the sequence so this can be driven headlessly
    // (no manual taps) — see the class doc for the scenario this exercises.
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoRun());
  }

  static const _hybridPoc = MethodChannel('hybrid_poc');

  Future<void> _autoRun() async {
    _append('--- autorun starting ---');
    // Let SR capture start (native config poll can take up to ~30s) and emit
    // its first Meta+FullSnapshot before we touch anything.
    await Future<void>.delayed(const Duration(seconds: 8));
    await _changeFlutterContent(3);
    for (var cycle = 1; cycle <= 2; cycle++) {
      await _handOffToNativeScreen(cycle);
      await _changeFlutterContent(5);
    }
    _append('--- autorun done ---');
  }

  Future<void> _changeFlutterContent(int steps) async {
    for (var i = 0; i < steps; i++) {
      setState(() {
        _counter++;
        if (i == 2) _items.shuffle();
      });
      await Future<void>.delayed(const Duration(seconds: 2));
    }
  }

  /// One Flutter → native → Flutter round trip.
  Future<void> _handOffToNativeScreen(int cycle) async {
    await _run('[$cycle] suspend Flutter capture',
        () async => NewrelicMobile.instance.debugSuspendSessionReplayCapture());
    await _run('[$cycle] present native screen',
        () => _hybridPoc.invokeMethod<bool>('presentNativeScreen', {'seconds': 8}));
    // Only start native capture once the native screen is showing, so its
    // first frame (a Meta + FullSnapshot) isn't of the Flutter surface.
    await _run(
        '[$cycle] native capture ON (externalCaptureSource=false)',
        () => NewrelicMobile.instance
            .debugSetSessionReplayExternalCaptureSource(false));
    await _run('[$cycle] native screen dismissed',
        () => _hybridPoc.invokeMethod<bool>('waitForNativeScreenDismissed'));
    await _run(
        '[$cycle] native capture OFF (externalCaptureSource=true)',
        () => NewrelicMobile.instance
            .debugSetSessionReplayExternalCaptureSource(true));
    await _run('[$cycle] resume Flutter capture (fresh Meta+Full)',
        () async => NewrelicMobile.instance.debugResumeSessionReplayCapture());
  }

  Future<void> _run(String label, Future<Object?> Function() call) async {
    final sessionId = await NewrelicMobile.instance.currentSessionId();
    try {
      final result = await call();
      _append('$label → $result  (sessionId=$sessionId)');
    } catch (e) {
      _append('$label → ERROR: $e  (sessionId=$sessionId)');
    }
  }

  void _append(String line) {
    debugPrint('[HybridTogglePoC] $line');
    setState(() {
      _log.insert(0, line);
      if (_log.length > 40) _log.removeLast();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Hybrid Capture-Toggle PoC')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Counter: $_counter',
                    style: const TextStyle(fontSize: 20)),
                ElevatedButton(
                  onPressed: () => setState(() => _counter++),
                  child: const Text('Increment'),
                ),
              ],
            ),
          ),
          ElevatedButton(
            onPressed: () => _handOffToNativeScreen(0),
            child: const Text('Hand off to a native screen (8s)'),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                ElevatedButton(
                  onPressed: () => setState(() => _items.shuffle()),
                  child: const Text('Shuffle list'),
                ),
                const SizedBox(width: 12),
                ElevatedButton(
                  onPressed: () => setState(
                      () => _items.add('Item #${_items.length + 1}')),
                  child: const Text('Add item'),
                ),
              ],
            ),
          ),
          const Divider(),
          Expanded(
            flex: 1,
            child: ListView.builder(
              itemCount: _items.length,
              itemBuilder: (context, i) =>
                  ListTile(title: Text(_items[i])),
            ),
          ),
          const Divider(),
          Expanded(
            flex: 2,
            child: ListView.builder(
              itemCount: _log.length,
              itemBuilder: (context, i) => Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: 12, vertical: 2),
                child: Text(_log[i],
                    style: const TextStyle(
                        fontFamily: 'monospace', fontSize: 12)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// TEST-ONLY (2026-10-12): target for an NR1 Class override rule.
class ClassRuleProbe extends StatelessWidget {
  const ClassRuleProbe({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) =>
      const Text('D: inside ClassRuleProbe (class rule)');
}

/// TEST-ONLY (2026-10-12): NR1 identifier override rules (nr-mask / nr-unmask)
/// applied to Flutter through `nrKey`. Logs the keys the native config delivers,
/// then sends an error after 15 s so an error-mode buffer uploads.
class MaskKeyCheckScreen extends StatefulWidget {
  const MaskKeyCheckScreen({Key? key}) : super(key: key);

  @override
  State<MaskKeyCheckScreen> createState() => _MaskKeyCheckScreenState();
}

class _MaskKeyCheckScreenState extends State<MaskKeyCheckScreen> {
  static const _nr = MethodChannel('newrelic_mobile');
  String _keys = 'reading config…';

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    await Future<void>.delayed(const Duration(seconds: 3));
    final dynamic cfg = await _nr.invokeMethod('getSessionReplayConfiguration');
    final session = await NewrelicMobile.instance.currentSessionId();
    final line = cfg is Map
        ? 'mode=${cfg['recordingMode']} appText=${cfg['maskApplicationText']} '
            'maskedKeys=${cfg['maskedKeys']} unmaskedKeys=${cfg['unmaskedKeys']} '
            'maskedClasses=${cfg['maskedClasses']} unmaskedClasses=${cfg['unmaskedClasses']}'
        : 'no config';
    debugPrint('[MaskKeyCheck] $line | session=$session');
    if (mounted) setState(() => _keys = line);
    await Future<void>.delayed(const Duration(seconds: 12));
    NewrelicMobile.instance
        .recordError('mask key check: flush', StackTrace.current);
    debugPrint('[MaskKeyCheck] recordError sent | session=$session');
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Mask key check')),
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('A: plain text, no key'),
            const SizedBox(height: 16),
            const NRMaskKey(
                nrKey: 'nr-mask', child: Text('B: wrapped in nr-mask')),
            const SizedBox(height: 16),
            const NRMaskKey(
                nrKey: 'nr-unmask', child: Text('C: wrapped in nr-unmask')),
            const SizedBox(height: 16),
            const ClassRuleProbe(),
            const SizedBox(height: 32),
            Text(_keys, style: const TextStyle(fontSize: 12)),
          ]),
        ),
      );
}

/// TEST-ONLY (2026-10-08): crash during error-mode buffering. Waits 25 s so the
/// native error buffer fills (no error, so nothing flushes), then crashes the
/// app natively. A marker file stops the relaunch from crashing again, so the
/// next launch can upload the crashed session's buffer.
class CrashCheckScreen extends StatefulWidget {
  const CrashCheckScreen({Key? key}) : super(key: key);

  @override
  State<CrashCheckScreen> createState() => _CrashCheckScreenState();
}

class _CrashCheckScreenState extends State<CrashCheckScreen> {
  int _counter = 0;
  Timer? _timer;
  String _status = 'starting';

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(
        const Duration(seconds: 1), (_) => setState(() => _counter++));
    _run();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _run() async {
    final marker = File('${Directory.systemTemp.path}/sr_crash_check_done');
    var session = await NewrelicMobile.instance.currentSessionId();
    if (marker.existsSync()) {
      debugPrint('[CrashCheck] relaunch after crash | session=$session');
      setState(() => _status = 'relaunched after crash (session $session)');
      return;
    }
    var crashSession = session;
    if (Platform.isIOS) {
      // iOS agent bug: the first session after a cold launch has no sampling
      // seed and always records in full. A new session gets real seeds.
      final run = DateTime.now().millisecondsSinceEpoch;
      await NewrelicMobile.instance.setUserId('crash-a-$run');
      await Future<void>.delayed(const Duration(seconds: 2));
      await NewrelicMobile.instance.setUserId('crash-b-$run');
      await Future<void>.delayed(const Duration(seconds: 3));
      crashSession = await NewrelicMobile.instance.currentSessionId();
    }
    debugPrint('[CrashCheck] buffering 25s then crash | session=$crashSession');
    setState(() => _status = 'buffering 25 s, then crashing (session $crashSession)');
    await Future<void>.delayed(const Duration(seconds: 25));
    session = crashSession;
    marker.writeAsStringSync('done');
    debugPrint('[CrashCheck] crashing now | session=$session');
    NewrelicMobile.instance.crashNow(name: 'SR crash check');
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('SR crash check')),
        body: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('Counter: $_counter', style: const TextStyle(fontSize: 32)),
            const SizedBox(height: 16),
            Text(_status),
          ]),
        ),
      );
}

/// TEST-ONLY: autorun checks for the CDD — error mode end to end (1),
/// hasReplay on the resulting sessions (2, checked in NR1 afterwards), and
/// session reset through setUserId (3). Every step is logged as `[CddCheck]`
/// with the native session id, so the sessions can be found in NR1.
class CddChecksScreen extends StatefulWidget {
  const CddChecksScreen({Key? key}) : super(key: key);

  @override
  State<CddChecksScreen> createState() => _CddChecksScreenState();
}

class _CddChecksScreenState extends State<CddChecksScreen> {
  static const _nr = MethodChannel('newrelic_mobile');
  final List<String> _log = [];
  Timer? _timer;
  int _counter = 0;

  @override
  void initState() {
    super.initState();
    // Keep Flutter content changing so the replay shows when it's live.
    _timer = Timer.periodic(
        const Duration(seconds: 1), (_) => setState(() => _counter++));
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoRun());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _autoRun() async {
    await _mark('--- cdd checks starting ---');
    // Let the recording mode resolve and capture start.
    await Future<void>.delayed(const Duration(seconds: 12));
    await _mark('C0 initial state');

    // 1. Error mode: nothing should upload during the window; the error
    // flushes the last ~15 s and switches the session to full.
    await _mark('E1 buffering 20s (expect no uploads if mode=error)');
    await Future<void>.delayed(const Duration(seconds: 20));
    NewrelicMobile.instance
        .recordError('CDD check: error-mode flush', StackTrace.current);
    await _mark('E2 recordError sent');
    await Future<void>.delayed(const Duration(seconds: 20));
    await _mark('E3 20s after error (expect full-mode uploads)');

    // 3. Session reset through setUserId. A first-ever userId keeps the
    // session; replacing it starts a new one.
    final run = DateTime.now().millisecondsSinceEpoch;
    await NewrelicMobile.instance.setUserId('cdd-a-$run');
    await Future<void>.delayed(const Duration(seconds: 3));
    await _mark('U1 setUserId cdd-a-$run');
    await Future<void>.delayed(const Duration(seconds: 8));
    await NewrelicMobile.instance.setUserId('cdd-b-$run');
    await Future<void>.delayed(const Duration(seconds: 5));
    await _mark('U2 setUserId cdd-b-$run (expect new session id)');
    await Future<void>.delayed(const Duration(seconds: 10));
    // In error mode the new session buffers again; an error flushes it so
    // the new session has a replay to check.
    NewrelicMobile.instance
        .recordError('CDD check: flush after setUserId', StackTrace.current);
    await _mark('U3 recordError sent in the new session');
    await Future<void>.delayed(const Duration(seconds: 20));
    await _mark('--- cdd checks done ---');
  }

  Future<void> _mark(String label) async {
    String session = '?';
    String mode = '?';
    try {
      session = await NewrelicMobile.instance.currentSessionId();
      final dynamic cfg = await _nr.invokeMethod('getSessionReplayConfiguration');
      if (cfg is Map) mode = '${cfg['recordingMode']}';
    } catch (e) {
      mode = 'err $e';
    }
    final line =
        '$label | session=$session mode=$mode @${DateTime.now().millisecondsSinceEpoch}';
    debugPrint('[CddCheck] $line');
    if (!mounted) return;
    setState(() {
      _log.insert(0, line);
      if (_log.length > 40) _log.removeLast();
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('CDD checks')),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text('Flutter counter: $_counter',
                  style: const TextStyle(fontSize: 22)),
            ),
            const Divider(),
            Expanded(
              child: ListView.builder(
                itemCount: _log.length,
                itemBuilder: (context, i) => Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                  child: Text(_log[i],
                      style: const TextStyle(
                          fontFamily: 'monospace', fontSize: 12)),
                ),
              ),
            ),
          ],
        ),
      );
}

/// TEST-ONLY: masking and offline checks for the CDD. The screen shows one of
/// each masking case with a label saying what the player should show; the
/// counter keeps ticking so an offline gap would be visible. The host toggles
/// airplane mode between the O1/O2 markers.
class SrExtraChecksScreen extends StatefulWidget {
  const SrExtraChecksScreen({Key? key}) : super(key: key);

  @override
  State<SrExtraChecksScreen> createState() => _SrExtraChecksScreenState();
}

class _SrExtraChecksScreenState extends State<SrExtraChecksScreen> {
  final _password = TextEditingController(text: 'hunter2-secret');
  final _unmaskedPassword = TextEditingController(text: 'still-a-secret');
  final _typed = TextEditingController(text: 'typed input text');
  Timer? _timer;
  int _counter = 0;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(
        const Duration(seconds: 1), (_) => setState(() => _counter++));
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoRun());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _password.dispose();
    _unmaskedPassword.dispose();
    _typed.dispose();
    super.dispose();
  }

  Future<void> _autoRun() async {
    await _mark('--- sr checks starting ---');
    await Future<void>.delayed(const Duration(seconds: 20));
    await _mark('O1 READY-OFFLINE');
    await Future<void>.delayed(const Duration(seconds: 30));
    await _mark('O2 READY-ONLINE');
    await Future<void>.delayed(const Duration(seconds: 90));
    await _mark('--- sr checks done ---');
  }

  Future<void> _mark(String label) async {
    String session = '?';
    try {
      session = await NewrelicMobile.instance.currentSessionId();
    } catch (_) {}
    debugPrint('[SrCheck] $label | session=$session counter=$_counter '
        '@${DateTime.now().millisecondsSinceEpoch}');
  }

  Widget _case(String expect, Widget child) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // The expectation label is itself app text, so it masks too
            // unless it sits in an unmasked region.
            NRUnmaskedRegion(
              child: Text('EXPECT: $expect',
                  style: const TextStyle(fontSize: 11, color: Colors.grey)),
            ),
            child,
          ],
        ),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('SR checks')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            NRUnmaskedRegion(
              child: Text('Counter: $_counter',
                  style: const TextStyle(fontSize: 22)),
            ),
            const Divider(),
            _case('masked (app text, server flag)',
                const Text('Plain app text')),
            _case('masked (user input, server flag)',
                TextField(controller: _typed)),
            _case('masked (password always)',
                TextField(controller: _password, obscureText: true)),
            _case('masked (NRMaskedRegion)',
                const NRMaskedRegion(child: Text('Card 4111 1111 1111 1111'))),
            _case('VISIBLE (NRUnmaskedRegion beats the server flag)',
                const NRUnmaskedRegion(child: Text('Unmasked text is readable'))),
            _case('masked (password beats NRUnmaskedRegion)',
                NRUnmaskedRegion(
                  child: TextField(
                      controller: _unmaskedPassword, obscureText: true),
                )),
            _case('empty box (NRBlock hides the subtree)',
                NRBlock(
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    color: Colors.teal.shade100,
                    child: const Text('Blocked content'),
                  ),
                )),
          ],
        ),
      );
}
