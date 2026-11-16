import 'package:material_ui/material_ui.dart';
import 'package:modulo/widgets/empty_state.dart';

class SearchPage extends StatelessWidget {
  const SearchPage({super.key});

  @override
  Widget build(BuildContext context) {
    return const EmptyState(
      icon: Icons.search,
      title: 'Search is not available yet',
      message: 'It arrives once the library has something to find.',
    );
  }
}
