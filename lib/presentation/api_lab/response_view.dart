import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../routes/app_pages.dart';
import '../../app/utils/custom_widgets/df_components.dart';
import '../../app/utils/custom_widgets/df_io.dart';
import '../../app/utils/custom_widgets/df_page.dart';
import '../../data/repositories/api_lab/api_history.dart';
import '../../domain/api_lab/http_types.dart';
import '../../data/services/api_lab/api_lab_service.dart';
import 'widgets/response_panel.dart';

/// API-S08 dedicated response screen: the latest editor execution, or a saved response
/// (`arguments: {'savedId': id}`).
class ResponseController extends GetxController {
  final result = Rxn<ExecutionResult>();
  final saved = Rxn<SavedResponse>();
  final loading = true.obs;

  @override
  void onInit() {
    super.onInit();
    _load();
  }

  Future<void> _load() async {
    final args = Get.arguments is Map ? Get.arguments as Map : const {};
    final id = args['savedId'] as String?;
    if (id != null) {
      await ApiHistoryStore.to.ensureLoaded();
      saved.value = ApiHistoryStore.to.saved(id);
    } else {
      result.value = ApiLabService.to.lastResult.value;
    }
    loading.value = false;
  }

  ApiResponseData? get response => saved.value?.toResponseData() ?? result.value?.response;
}

class ResponseBinding extends Bindings {
  @override
  void dependencies() => Get.lazyPut(() => ResponseController());
}

class ResponseView extends GetView<ResponseController> {
  const ResponseView({super.key});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final r = controller.response;
      final s = controller.saved.value;
      return DfPage(
        title: s == null ? 'Response' : 'Saved response',
        toolId: 'api.request',
        bottom: r == null
            ? null
            : DfPrimaryBar(children: [
                OutlinedButton.icon(onPressed: Get.back<void>, icon: const Icon(Icons.arrow_back_rounded), label: Text(s == null ? 'Back to request' : 'Back')),
                FilledButton.icon(
                  onPressed: () => DfFeedback.copy(BodyInfo.of(r).pretty ?? BodyInfo.of(r).text, what: 'Response'),
                  icon: const Icon(Icons.copy_rounded),
                  label: const Text('Copy'),
                ),
              ]),
        body: controller.loading.value
            ? const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
            : r == null
                ? DfEmptyState(
                    icon: Icons.inbox_rounded,
                    title: 'No response yet',
                    message: 'Send a request to see its response here.',
                    action: 'New request',
                    onAction: () => Get.offNamed<void>(PageNames.apiRequest),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (s != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: DfBanner('Saved "${s.name}"${s.truncated ? ' · body stored up to the first 2 MB' : ''}.', tone: DfTone.info),
                        ),
                      ResponsePanel(response: r, result: controller.result.value, name: s?.name ?? controller.result.value?.request.name ?? 'Response', requestId: s?.requestId ?? controller.result.value?.request.id, allowSave: s == null),
                    ],
                  ),
      );
    });
  }
}
