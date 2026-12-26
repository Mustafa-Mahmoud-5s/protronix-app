import 'package:flutter/material.dart';
import 'controller.dart';

const bg = Color(0xFF10151A), card = Color(0xFF1B232B), line = Color(0xFF2C3742);
const accent = Color(0xFF23C48E), warn = Color(0xFFF5A623);
const glyphs = [Icons.lightbulb_outline, Icons.power, Icons.air, Icons.water_drop_outlined,
  Icons.local_fire_department_outlined, Icons.tv];

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final c = RelayController()..start();
  runApp(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      brightness: Brightness.dark,
      colorScheme: const ColorScheme.dark(primary: accent, surface: card),
      scaffoldBackgroundColor: bg,
    ),
    home: Login(c),
  ));
}

const appUser = 'Protronix', appPass = 'Pro001';

class Logo extends StatelessWidget {
  const Logo({super.key, this.size = 36});
  final double size;
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.bolt, color: accent, size: size * 1.2),
        Text('Protronix',
            style: TextStyle(fontSize: size, fontWeight: FontWeight.w800, color: Colors.white)),
      ]);
}

class Login extends StatefulWidget {
  const Login(this.c, {super.key});
  final RelayController c;
  @override
  State<Login> createState() => _LoginState();
}

class _LoginState extends State<Login> {
  final user = TextEditingController(), pass = TextEditingController();
  bool wrong = false;

  void submit() {
    if (user.text.trim() == appUser && pass.text == appPass) {
      Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => Dashboard(widget.c)));
    } else {
      setState(() => wrong = true);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(28),
            child: Column(children: [
              const Logo(),
              const SizedBox(height: 32),
              TextField(controller: user, decoration: const InputDecoration(labelText: 'User')),
              const SizedBox(height: 12),
              TextField(
                  controller: pass,
                  obscureText: true,
                  onSubmitted: (_) => submit(),
                  decoration: InputDecoration(
                      labelText: 'Password',
                      errorText: wrong ? 'Wrong user or password' : null)),
              const SizedBox(height: 24),
              SizedBox(width: double.infinity, child: FilledButton(onPressed: submit, child: const Text('Log in'))),
            ]),
          ),
        ),
      );
}

class Dashboard extends StatelessWidget {
  const Dashboard(this.c, {super.key});
  final RelayController c;

  BoxDecoration box([bool on = false]) => BoxDecoration(
        color: card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: on ? accent : line),
        boxShadow: on ? [BoxShadow(color: accent.withOpacity(.3), blurRadius: 16)] : null,
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: c,
        builder: (context, _) => Scaffold(
          appBar: AppBar(backgroundColor: bg, title: const Logo(size: 22), actions: [
            IconButton(tooltip: 'Activity log', icon: const Icon(Icons.history), onPressed: () => showLog(context)),
            IconButton(tooltip: 'Connection settings', icon: const Icon(Icons.settings), onPressed: () => settings(context)),
          ]),
          body: ListView(padding: const EdgeInsets.all(14), children: [
            connectionBar(),
            if (!c.online) banner('Reconnecting. Stay near the device or check its IP address.'),
            if (c.error != null) banner(c.error!),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: FilledButton(onPressed: c.online ? () => c.setAll(true) : null, child: const Text('All ON'))),
              const SizedBox(width: 12),
              Expanded(child: OutlinedButton(onPressed: c.online ? () => c.setAll(false) : null, child: const Text('All OFF'))),
            ]),
            const SizedBox(height: 12),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 220, mainAxisExtent: 150, crossAxisSpacing: 12, mainAxisSpacing: 12),
              itemCount: c.count,
              itemBuilder: (context, i) => tile(context, i),
            ),
          ]),
        ),
      );

  Widget connectionBar() {
    final rssi = c.wifiUp ? c.wifiRssi : c.bleRssi;
    final color = c.online ? accent : warn;
    return Container(
      decoration: box(),
      padding: const EdgeInsets.all(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Chip(avatar: Icon(Icons.circle, size: 10, color: color), label: Text(c.transport)),
          const Spacer(),
          Icon(Icons.signal_cellular_alt, size: 18, color: color),
          Text(c.online && rssi != 0 ? ' $rssi dBm' : ' no signal data'),
        ]),
        Text('IP ${c.ip}   MAC ${c.mac}', style: const TextStyle(color: Colors.white60, fontSize: 12)),
        const SizedBox(height: 8),
        SegmentedButton<Mode>(
          segments: const [
            ButtonSegment(value: Mode.auto, label: Text('Auto')),
            ButtonSegment(value: Mode.wifi, label: Text('Wi-Fi')),
            ButtonSegment(value: Mode.ble, label: Text('BLE')),
          ],
          selected: {c.mode},
          onSelectionChanged: (s) => c.setMode(s.first),
        ),
      ]),
    );
  }

  Widget banner(String text) => Container(
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.all(10),
        decoration: box().copyWith(border: Border.all(color: warn)),
        child: Text(text),
      );

  Widget tile(BuildContext context, int i) {
    final on = c.isOn(i);
    return GestureDetector(
      onLongPress: () => edit(context, i),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        decoration: box(on && c.online),
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(glyphs[c.icons[i]], color: on ? accent : Colors.white54),
            const Spacer(),
            IconButton(tooltip: 'Rename', icon: const Icon(Icons.edit, size: 16), onPressed: () => edit(context, i)),
          ]),
          const Spacer(),
          Text(c.names[i], maxLines: 1, overflow: TextOverflow.ellipsis),
          Row(children: [
            Text(c.isPending(i) ? 'Sending' : !c.online ? 'Unknown' : on ? 'ON' : 'OFF',
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            const Spacer(),
            Switch(value: on, onChanged: c.online ? (v) => c.setRelay(i, v) : null),
          ]),
        ]),
      ),
    );
  }

  void edit(BuildContext context, int i) {
    final name = TextEditingController(text: c.names[i]);
    var icon = c.icons[i];
    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, set) => AlertDialog(
          title: Text('Edit channel ${i + 1}'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: name, maxLength: 24),
            Wrap(children: [
              for (var g = 0; g < glyphs.length; g++)
                IconButton(
                    icon: Icon(glyphs[g], color: g == icon ? accent : Colors.white54),
                    onPressed: () => set(() => icon = g)),
            ]),
          ]),
          actions: [
            FilledButton(
                onPressed: () {
                  c.customize(i, name.text, icon);
                  Navigator.pop(context);
                },
                child: const Text('Save')),
          ],
        ),
      ),
    );
  }

  void settings(BuildContext context) {
    final host = TextEditingController(text: c.host);
    final key = TextEditingController(text: c.key);
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Connection settings'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: host, decoration: const InputDecoration(labelText: 'Device IP')),
          TextField(controller: key, obscureText: true, decoration: const InputDecoration(labelText: 'Device key')),
        ]),
        actions: [
          FilledButton(
              onPressed: () {
                c.saveConnection(host.text, key.text);
                Navigator.pop(context);
              },
              child: const Text('Save')),
        ],
      ),
    );
  }

  void showLog(BuildContext context) => showModalBottomSheet(
        context: context,
        builder: (context) => ListenableBuilder(
          listenable: c,
          builder: (context, _) => c.log.isEmpty
              ? const Center(child: Text('Switch a channel to start the log.'))
              : ListView(children: [
                  for (final e in c.log)
                    ListTile(
                      title: Text(e.text),
                      subtitle: Text(TimeOfDay.fromDateTime(e.time).format(context)),
                      trailing: Text(e.source),
                    ),
                ]),
        ),
      );
}
