import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:juamea/core/core.dart';
import 'package:juamea/presentation/bloc/bloc.dart';
import 'package:juamea/presentation/widgets/widgets.dart';

class ChatPage extends StatefulWidget {
  const ChatPage({super.key});

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> with WidgetsBindingObserver {
  final TextEditingController _messageController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _inputFocusNode = FocusNode();
  bool _isListening = false;
  String _activeSpeakingText = "";
  double _lastKeyboardInset = 0.0;
  bool _didInitialScroll = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _inputFocusNode.addListener(() {
      if (_inputFocusNode.hasFocus) {
        _scheduleScrollToBottom(immediate: false, extraDelayMs: 180);
      }
    });
    VoiceService.instance.onTtsComplete = () {
      if (mounted) {
        setState(() => _activeSpeakingText = "");
      }
    };
    context.read<ChatCubit>().loadChatHistory();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _inputFocusNode.dispose();
    _messageController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!mounted) return;
    final view = View.of(context);
    final bottomInset = view.viewInsets.bottom / view.devicePixelRatio;
    if (bottomInset > _lastKeyboardInset) {
      // Keyboard opened or grew: immediately raise latest message above keyboard.
      _scheduleScrollToBottom(immediate: true, extraDelayMs: 60);
      _scheduleScrollToBottom(immediate: false, extraDelayMs: 220);
    }
    _lastKeyboardInset = bottomInset;
  }

  void _scheduleScrollToBottom({bool immediate = false, int extraDelayMs = 0}) {
    void doScroll() {
      if (!mounted || !_scrollController.hasClients) return;
      final target = _scrollController.position.maxScrollExtent;
      if (immediate) {
        _scrollController.jumpTo(target);
      } else {
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      doScroll();
      if (extraDelayMs > 0) {
        Future.delayed(Duration(milliseconds: extraDelayMs), doScroll);
      }
    });
  }

  void _toggleMic() async {
    if (_isListening) {
      await VoiceService.instance.stopListening();
      if (mounted) {
        setState(() => _isListening = false);
      }
    } else {
      setState(() => _isListening = true);
      await VoiceService.instance.startListening(
        onResult: (recognizedText) {
          if (_isListening && mounted) {
            setState(() {
              _messageController.text = recognizedText;
            });
          }
        },
        onDone: () {
          if (mounted) {
            setState(() => _isListening = false);
          }
        },
      );
    }
  }

  void _speakMessage(String text) async {
    if (_activeSpeakingText == text) {
      await VoiceService.instance.stopSpeaking();
      if (mounted) {
        setState(() => _activeSpeakingText = "");
      }
    } else {
      if (mounted) {
        setState(() => _activeSpeakingText = text);
      }
      await VoiceService.instance.speak(text);
    }
  }

  void _submitMessage() {
    final text = _messageController.text;
    if (text.trim().isNotEmpty) {
      if (_isListening) {
        setState(() => _isListening = false);
        VoiceService.instance.cancelListening();
      }
      context.read<ChatCubit>().sendMessage(text);
      _messageController.clear();
      _scheduleScrollToBottom(immediate: false, extraDelayMs: 80);
    }
  }

  Future<void> _showClearConfirmationDialog(JuameaStringsData strings) async {
    final bool? confirm = await showDialog<bool>(
      context: context,
      builder: (context) {
        return AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppSize.r20),
          ),
          backgroundColor: AppColors.cardCleanWhite,
          title: Row(
            children: [
              const HugeIcon(icon: AppIcons.alert, color: Colors.redAccent, size: 28),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  strings.chatClearTitle,
                  style: const TextStyle(
                    fontFamily: 'Figtree',
                    fontWeight: FontWeight.bold,
                    fontSize: 20,
                    color: AppColors.textCharcoal,
                  ),
                ),
              ),
            ],
          ),
          content: Text(
            strings.chatClearBody,
            style: const TextStyle(
              fontFamily: 'Figtree',
              fontSize: 14,
              color: AppColors.textGrey,
              height: 1.4,
            ),
          ),
          actionsPadding: const EdgeInsets.symmetric(
            horizontal: AppSize.p16,
            vertical: AppSize.p12,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(
                strings.cancelBtn,
                style: const TextStyle(
                  fontFamily: 'Figtree',
                  fontWeight: FontWeight.bold,
                  color: AppColors.textGrey,
                ),
              ),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(context).pop(true),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.redAccent,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppSize.r12),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSize.p16,
                  vertical: AppSize.p8,
                ),
              ),
              child: Text(
                strings.deleteBtn,
                style: const TextStyle(
                  fontFamily: 'Figtree',
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        );
      },
    );

    if (confirm == true && mounted) {
      context.read<ChatCubit>().clearConversation();
      context.read<HomeCubit>().loadDashboard(); // Refresh calendar too
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.watch<LocaleCubit>().state.strings;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            // Fixed Non-scrollable Custom Header Row
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSize.p16,
                vertical: AppSize.p8,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Container(
                        width: 34,
                        height: 34,
                        decoration: const BoxDecoration(
                          color: Colors.white,
                          shape: BoxShape.circle,
                        ),
                        padding: const EdgeInsets.all(4),
                        child: Image.asset('assets/images/logo.png'),
                      ),
                      const SizedBox(width: AppSize.p8),
                      const Text(
                        "Juamea",
                        style: TextStyle(
                          fontFamily: 'Urbanist',
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.4,
                          fontSize: 24,
                          color: AppColors.primaryForestGreen,
                        ),
                      ),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        onPressed: () async {
                          final chatCubit = context.read<ChatCubit>();
                          await JuameaModelModal.show(context);
                          if (mounted) {
                            chatCubit.refreshModelStatus();
                          }
                        },
                        icon: const HugeIcon(
                          icon: AppIcons.download,
                          color: AppColors.primaryForestGreen,
                          size: AppSize.iconMd,
                        ),
                        tooltip: strings.chatModelTooltip,
                      ),
                      const SizedBox(width: 14),
                      IconButton(
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        onPressed: () => _showClearConfirmationDialog(strings),
                        icon: const HugeIcon(
                          icon: AppIcons.delete,
                          color: AppColors.primaryForestGreen,
                          size: AppSize.iconMd,
                        ),
                        tooltip: strings.chatClearTooltip,
                      ),
                    ],
                  ),
                ],
              ),
            ),

            // Chat content viewport
            Expanded(
              child: BlocConsumer<ChatCubit, ChatState>(
                listener: (context, state) {
                  if (state is ChatLoaded) {
                    if (!_didInitialScroll) {
                      _didInitialScroll = true;
                      _scheduleScrollToBottom(immediate: true, extraDelayMs: 120);
                    } else {
                      _scheduleScrollToBottom(
                        immediate: state.isStreaming,
                        extraDelayMs: 60,
                      );
                    }

                    // If the local function call updated the calendar, reload the dashboard elements in background
                    if (state.systemNotification != null) {
                      context.read<HomeCubit>().loadDashboard();
                    }
                  }
                },
                builder: (context, state) {
                  if (state is ChatLoading) {
                    return const Center(
                      child: CircularProgressIndicator(
                        valueColor: AlwaysStoppedAnimation<Color>(
                          AppColors.primaryForestGreen,
                        ),
                      ),
                    );
                  } else if (state is ChatError) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(AppSize.p24),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const HugeIcon(
                              icon: AppIcons.alert,
                              color: AppColors.errorRed,
                              size: AppSize.iconXl,
                            ),
                            const SizedBox(height: AppSize.p16),
                            Text(
                              "Error: ${state.error}",
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: AppSize.p16),
                            ElevatedButton(
                              onPressed: () =>
                                  context.read<ChatCubit>().loadChatHistory(),
                              child: Text(strings.retryBtn),
                            ),
                          ],
                        ),
                      ),
                    );
                  } else if (state is ChatLoaded) {
                    return Column(
                      children: [
                        // Top banner for structural function calling update alerts
                        if (state.systemNotification != null)
                          Container(
                            width: double.infinity,
                            color: AppColors.primaryForestGreen.withValues(
                              alpha: 0.08,
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSize.p16,
                              vertical: 10.0,
                            ),
                            child: Row(
                              children: [
                                const HugeIcon(
                                  icon: AppIcons.home,
                                  color: AppColors.primaryForestGreen,
                                  size: 20.0,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    state.systemNotification!,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.primaryForestGreen,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),

                        // Chat Messages viewport
                        Expanded(
                          child: GestureDetector(
                            onTap: () => FocusScope.of(context).unfocus(),
                            behavior: HitTestBehavior.translucent,
                            child: ListView.builder(
                              controller: _scrollController,
                              padding: const EdgeInsets.fromLTRB(
                                AppSize.p16,
                                AppSize.p8,
                                AppSize.p16,
                                AppSize.p16,
                              ),
                              itemCount: state.messages.length,
                              itemBuilder: (context, index) {
                                final message = state.messages[index];
                                final isLast =
                                    index == state.messages.length - 1;
                                final isLastAndStreaming =
                                    isLast && state.isStreaming;
                                return _buildMessageBubble(
                                  message,
                                  isLastAndStreaming,
                                  state.isModelMissing,
                                  strings,
                                );
                              },
                            ),
                          ),
                        ),

                        // Direct download prompt banner when optional chat model is not installed yet
                        if (state.isModelMissing)
                          Container(
                            width: double.infinity,
                            margin: const EdgeInsets.fromLTRB(AppSize.p16, 4, AppSize.p16, 6),
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                            decoration: BoxDecoration(
                              color: AppColors.primaryForestGreen.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: AppColors.primaryForestGreen.withValues(alpha: 0.25),
                              ),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    strings.chatMissingBannerText,
                                    style: const TextStyle(
                                      fontFamily: 'Figtree',
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.textCharcoal,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                ElevatedButton(
                                  onPressed: () async {
                                    final chatCubit = context.read<ChatCubit>();
                                    await JuameaModelModal.show(context);
                                    if (mounted) {
                                      chatCubit.refreshModelStatus();
                                    }
                                  },
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: AppColors.primaryForestGreen,
                                    foregroundColor: Colors.white,
                                    elevation: 0,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 8,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                  ),
                                  child: Text(
                                    strings.chatDownloadBtnShort,
                                    style: const TextStyle(
                                      fontFamily: 'Figtree',
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),

                        // Text Input area
                        _buildMessageInput(state.isStreaming, strings),
                      ],
                    );
                  }
                  return Container();
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMessageBubble(
    Message message,
    bool isLastAndStreaming,
    bool isModelMissing,
    JuameaStringsData strings,
  ) {
    final isUser = message.isUser;
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: AppSize.p12),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSize.p16,
          vertical: AppSize.p12,
        ),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.78,
        ),
        decoration: BoxDecoration(
          color: isUser
              ? AppColors.primaryForestGreen
              : AppColors.cardCleanWhite,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(AppSize.r16),
            topRight: const Radius.circular(AppSize.r16),
            bottomLeft: Radius.circular(isUser ? AppSize.r16 : 4.0),
            bottomRight: Radius.circular(isUser ? 4.0 : AppSize.r16),
          ),
          boxShadow: [
            if (!isUser)
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.03),
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
          ],
        ),
        child: isUser
            ? MarkdownBody(
                data: message.text,
                styleSheet: MarkdownStyleSheet(
                  p: const TextStyle(
                    color: Colors.white,
                    fontSize: 15.0,
                    height: 1.4,
                    fontFamily: 'Figtree',
                  ),
                  strong: const TextStyle(
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                    fontFamily: 'Figtree',
                  ),
                  em: const TextStyle(fontStyle: FontStyle.italic),
                  listBullet: const TextStyle(color: Colors.white70),
                ),
              )
            : (message.text.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.symmetric(vertical: 4.0),
                      child: ThreeDotBounce(
                        color: AppColors.primaryForestGreen,
                      ),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSize.p8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.primaryForestGreen.withValues(
                                  alpha: 0.08,
                                ),
                                borderRadius: BorderRadius.circular(
                                  AppSize.r12,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const HugeIcon(
                                    icon: AppIcons.check,
                                    size: 12.0,
                                    color: AppColors.primaryForestGreen,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    strings.faoBadgeLabel,
                                    style: const TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.bold,
                                      color: AppColors.primaryForestGreen,
                                      fontFamily: 'Figtree',
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            _activeSpeakingText == message.text
                                ? GestureDetector(
                                    onTap: () => _speakMessage(message.text),
                                    behavior: HitTestBehavior.opaque,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: AppSize.p8,
                                        vertical: 4,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Colors.redAccent.withValues(
                                          alpha: 0.12,
                                        ),
                                        borderRadius: BorderRadius.circular(20),
                                        border: Border.all(
                                          color: Colors.redAccent,
                                          width: 1.2,
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const HugeIcon(
                                            icon: AppIcons.stop,
                                            size: 14.0,
                                            color: Colors.redAccent,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            strings.stopLabel,
                                            style: const TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.bold,
                                              color: Colors.redAccent,
                                              fontFamily: 'Figtree',
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  )
                                : GestureDetector(
                                    onTap: () => _speakMessage(message.text),
                                    behavior: HitTestBehavior.opaque,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: AppSize.p8,
                                        vertical: 4,
                                      ),
                                      decoration: BoxDecoration(
                                        color: AppColors.primaryForestGreen
                                            .withValues(alpha: 0.10),
                                        borderRadius: BorderRadius.circular(20),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const HugeIcon(
                                            icon: AppIcons.play,
                                            size: 16.0,
                                            color: AppColors.primaryForestGreen,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            strings.listenLabel,
                                            style: const TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.bold,
                                              color:
                                                  AppColors.primaryForestGreen,
                                              fontFamily: 'Figtree',
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        MarkdownBody(
                          data: message.text,
                          styleSheet: MarkdownStyleSheet(
                            h1: const TextStyle(
                              fontFamily: 'Figtree',
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                              color: AppColors.primaryForestGreen,
                            ),
                            h2: const TextStyle(
                              fontFamily: 'Figtree',
                              fontWeight: FontWeight.bold,
                              fontSize: 15,
                              color: AppColors.primaryForestGreen,
                            ),
                            h3: const TextStyle(
                              fontFamily: 'Figtree',
                              fontWeight: FontWeight.bold,
                              fontSize: 14.5,
                              color: AppColors.primaryForestGreen,
                            ),
                            h4: const TextStyle(
                              fontFamily: 'Figtree',
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                              color: AppColors.primaryForestGreen,
                            ),
                            p: const TextStyle(
                              color: AppColors.textCharcoal,
                              fontSize: 14.5,
                              height: 1.45,
                              fontFamily: 'Figtree',
                            ),
                            strong: const TextStyle(
                              fontWeight: FontWeight.bold,
                              color: AppColors.textCharcoal,
                              fontFamily: 'Figtree',
                            ),
                            em: const TextStyle(
                              fontStyle: FontStyle.italic,
                              fontFamily: 'Figtree',
                            ),
                            listBullet: const TextStyle(
                              color: AppColors.primaryForestGreen,
                              fontFamily: 'Figtree',
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        if (isModelMissing && isJuameaMissingModelMessage(message.text)) ...[
                          const SizedBox(height: 12.0),
                          SizedBox(
                            width: double.infinity,
                            child: ElevatedButton.icon(
                              onPressed: () async {
                                final chatCubit = context.read<ChatCubit>();
                                await JuameaModelModal.show(context);
                                if (mounted) {
                                  chatCubit.refreshModelStatus();
                                }
                              },
                              icon: const HugeIcon(
                                icon: AppIcons.download,
                                size: 18.0,
                                color: Colors.white,
                              ),
                              label: Text(
                                strings.chatDownloadBtnFull,
                                style: const TextStyle(
                                  fontFamily: 'Figtree',
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13.5,
                                ),
                              ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: AppColors.primaryForestGreen,
                                foregroundColor: Colors.white,
                                elevation: 0,
                                padding: const EdgeInsets.symmetric(vertical: 10),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                            ),
                          ),
                        ],
                        if (isLastAndStreaming) ...[
                          const SizedBox(height: 8.0),
                          const ThreeDotBounce(
                            color: AppColors.primaryForestGreen,
                            size: 5.0,
                          ),
                        ],
                      ],
                    )),
      ),
    );
  }

  Widget _buildMessageInput(bool isStreaming, JuameaStringsData strings) {
    return Container(
      color: AppColors.cardCleanWhite,
      padding: const EdgeInsets.all(AppSize.p12),
      child: SafeArea(
        child: Row(
          children: [
            IconButton(
              onPressed: _toggleMic,
              style: IconButton.styleFrom(
                backgroundColor: _isListening
                    ? Colors.redAccent
                    : AppColors.primaryForestGreen.withValues(alpha: 0.1),
                padding: const EdgeInsets.all(10.0),
              ),
              icon: HugeIcon(
                icon: AppIcons.mic,
                color: _isListening
                    ? Colors.white
                    : AppColors.primaryForestGreen,
                size: 22.0,
              ),
              tooltip: _isListening
                  ? strings.micListeningTooltip
                  : strings.micVoiceTooltip,
            ),
            const SizedBox(width: AppSize.p8),
            Expanded(
              child: TextField(
                controller: _messageController,
                focusNode: _inputFocusNode,
                minLines: 1,
                maxLines: 5,
                keyboardType: TextInputType.multiline,
                onTap: () => _scheduleScrollToBottom(immediate: false, extraDelayMs: 180),
                onTapOutside: (event) => FocusScope.of(context).unfocus(),
                textCapitalization: TextLinesSpacing.hasUnderlyingSpacing
                    ? TextCapitalization.sentences
                    : TextCapitalization.none,
                decoration: InputDecoration(
                  hintText: strings.chatInputHint,
                  hintStyle: const TextStyle(
                    color: AppColors.textGrey,
                    fontSize: 14,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(20.0),
                    borderSide: BorderSide(
                      color: AppColors.primaryForestGreen.withValues(
                        alpha: 0.12,
                      ),
                    ),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(20.0),
                    borderSide: BorderSide(
                      color: AppColors.primaryForestGreen.withValues(
                        alpha: 0.12,
                      ),
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(20.0),
                    borderSide: const BorderSide(
                      color: AppColors.primaryForestGreen,
                    ),
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: AppSize.p16,
                    vertical: 10.0,
                  ),
                ),
                onSubmitted: (_) => _submitMessage(),
              ),
            ),
            const SizedBox(width: AppSize.p8),
            IconButton(
              onPressed: isStreaming ? null : _submitMessage,
              style: IconButton.styleFrom(
                backgroundColor: AppColors.primaryForestGreen,
                disabledBackgroundColor: AppColors.textGrey.withValues(
                  alpha: 0.2,
                ),
                shape: const CircleBorder(),
                padding: const EdgeInsets.all(AppSize.p12),
              ),
              icon: const HugeIcon(
                icon: AppIcons.send,
                color: Colors.white,
                size: 20.0,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class TextLinesSpacing {
  static const bool hasUnderlyingSpacing = true;
}

class ThreeDotBounce extends StatefulWidget {
  final Color color;
  final double size;

  const ThreeDotBounce({
    super.key,
    this.color = AppColors.primaryForestGreen,
    this.size = 6.0,
  });

  @override
  State<ThreeDotBounce> createState() => _ThreeDotBounceState();
}

class _ThreeDotBounceState extends State<ThreeDotBounce>
    with TickerProviderStateMixin {
  late List<AnimationController> _controllers;
  late List<Animation<double>> _animations;

  @override
  void initState() {
    super.initState();
    _controllers = List.generate(3, (index) {
      return AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 600),
      );
    });

    _animations = List.generate(3, (index) {
      return Tween<double>(begin: 0.0, end: -8.0).animate(
        CurvedAnimation(parent: _controllers[index], curve: Curves.easeInOut),
      );
    });

    for (int i = 0; i < 3; i++) {
      Future.delayed(Duration(milliseconds: i * 200), () {
        if (mounted) {
          _controllers[i].repeat(reverse: true);
        }
      });
    }
  }

  @override
  void dispose() {
    for (var controller in _controllers) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(3, (index) {
        return AnimatedBuilder(
          animation: _animations[index],
          builder: (context, child) {
            return Transform.translate(
              offset: Offset(0, _animations[index].value),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3.0),
                child: Container(
                  width: widget.size,
                  height: widget.size,
                  decoration: BoxDecoration(
                    color: widget.color.withValues(alpha: 0.8),
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            );
          },
        );
      }),
    );
  }
}
