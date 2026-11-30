import 'package:material_ui/material_ui.dart';
import 'package:subject_cutout_image/subject_cutout_image.dart';

/// Sample photos from the Flutter API docs assets.
const _base = 'https://flutter.github.io/assets-for-api-docs/assets/widgets';
const _urls = [
  '$_base/owl.jpg',
  '$_base/owl-2.jpg',
  '$_base/owl-3.jpg',
  '$_base/falcon.jpg',
  '$_base/puffin.jpg',
];

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Optional: load the persisted index so already-processed images show
  // their cutout on the very first frame.
  await SubjectCutoutController.instance.init();
  runApp(const ExampleApp());
}

/// Example application.
class ExampleApp extends StatelessWidget {
  /// Creates the example app.
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Subject cutout',
      theme: ThemeData(colorSchemeSeed: Colors.teal),
      home: const CutoutListPage(),
    );
  }
}

/// A list of network images with their backgrounds removed.
class CutoutListPage extends StatefulWidget {
  /// Creates the page.
  const CutoutListPage({super.key});

  @override
  State<CutoutListPage> createState() => _CutoutListPageState();
}

class _CutoutListPageState extends State<CutoutListPage> {
  final _controller = SubjectCutoutController.instance;
  String _stats = '';

  @override
  void initState() {
    super.initState();
    // Warm up every image in the background; rows that scroll into view
    // early still get priority because prefetch keeps at most one wave
    // queued.
    _controller.prefetch(_urls).then((_) {
      if (mounted) setState(() => _stats = _controller.stats.summary());
    });
  }

  @override
  Widget build(BuildContext context) {
    final supported = _controller.engine.supported;
    return Scaffold(
      appBar: AppBar(title: const Text('Subject cutout')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (!supported)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                  'Background removal is not available on this platform '
                  '(needs iOS 17+ on a real device or Android). '
                  'Showing fallbacks only.',
                ),
              ),
            ),
          for (final url in _urls)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  SubjectCutoutImage.square(
                    url: url,
                    size: 120,
                    fallback: ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: Image.network(url, fit: BoxFit.cover),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Text(
                      Uri.parse(url).pathSegments.last,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                ],
              ),
            ),
          if (_stats.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Text(_stats, style: Theme.of(context).textTheme.bodySmall),
            ),
        ],
      ),
    );
  }
}
