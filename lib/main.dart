import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:chess/chess.dart' as ch;
import 'package:stockfish/stockfish.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const CheckmateAssistantApp());
}

class CheckmateAssistantApp extends StatelessWidget {
  const CheckmateAssistantApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Checkmate! Stockfish Assistant',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0E1D2B),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF26C2A3),
          secondary: Color(0xFF81B64C),
          surface: Color(0xFF172C3E),
        ),
      ),
      home: const ChessAssistantScreen(),
    );
  }
}

class EngineLine {
  final int pvIndex;
  final String firstMoveUci;
  final String pvMoves;
  final int? cp; // centipawns from side-to-move perspective
  final int? mate;
  final bool isBrilliant;

  const EngineLine({
    required this.pvIndex,
    required this.firstMoveUci,
    required this.pvMoves,
    this.cp,
    this.mate,
    this.isBrilliant = false,
  });

  String get scoreLabel {
    if (mate != null) return mate! > 0 ? '+M$mate' : '-M${mate!.abs()}';
    if (cp == null) return '0.00';
    final val = cp! / 100.0;
    return val >= 0 ? '+${val.toStringAsFixed(2)}' : val.toStringAsFixed(2);
  }
}

class ChessAssistantScreen extends StatefulWidget {
  const ChessAssistantScreen({super.key});

  @override
  State<ChessAssistantScreen> createState() => _ChessAssistantScreenState();
}

class _ChessAssistantScreenState extends State<ChessAssistantScreen> {
  // Position after 1. e4 (matches the latest game screenshot)
  static const String _startAfterE4Fen =
      'rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 1';

  late ch.Chess _game;
  Stockfish? _stockfish;
  StreamSubscription<String>? _stdoutSub;

  bool _engineReady = false;
  bool _analyzing = false;
  bool _menuExpanded = true;
  bool _flipBoard = false;
  int _depth = 14;
  String? _selectedSquare;
  List<String> _legalTargets = [];

  final Map<int, EngineLine> _pvMap = {};
  List<EngineLine> _lines = [];
  String _statusText = 'جارٍ تشغيل Stockfish...';

  static const List<String> _files = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'];

  @override
  void initState() {
    super.initState();
    _game = ch.Chess.fromFEN(_startAfterE4Fen);
    _initStockfish();
  }

  Future<void> _initStockfish() async {
    try {
      _stockfish = Stockfish();
      _stdoutSub = _stockfish!.stdout.listen(_onEngineLine);

      // Wait until the native isolate reports ready
      for (int i = 0; i < 40; i++) {
        if (_stockfish!.state.value == StockfishState.ready) break;
        await Future.delayed(const Duration(milliseconds: 150));
      }

      if (!mounted) return;
      _stockfish!.stdin = 'uci';
      _stockfish!.stdin = 'setoption name MultiPV value 3';
      _stockfish!.stdin = 'isready';

      setState(() {
        _engineReady = true;
        _statusText = 'Stockfish جاهز';
      });
      _analyzePosition();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusText = 'خطأ في تشغيل المحرك: $e';
      });
    }
  }

  void _onEngineLine(String line) {
    if (!mounted) return;

    if (line.startsWith('info ') && line.contains(' pv ')) {
      final pvIndex = _extractInt(line, 'multipv') ?? 1;
      final cp = _extractInt(line, 'cp');
      final mate = _extractInt(line, 'mate');
      final pvPart = line.split(' pv ').last.trim();
      if (pvPart.isEmpty) return;

      final moves = pvPart.split(' ');
      final firstUci = moves.first;

      _pvMap[pvIndex] = EngineLine(
        pvIndex: pvIndex,
        firstMoveUci: firstUci,
        pvMoves: moves.take(5).join(' '),
        cp: cp,
        mate: mate,
      );

      _recomputeLinesWithBrilliant();
    } else if (line.startsWith('bestmove ')) {
      setState(() {
        _analyzing = false;
        _statusText = _lines.isNotEmpty
            ? 'أفضل نقلة: ${_lines.first.firstMoveUci}'
            : 'انتهى التحليل';
      });
    }
  }

  void _recomputeLinesWithBrilliant() {
    final sorted = _pvMap.values.toList()
      ..sort((a, b) => a.pvIndex.compareTo(b.pvIndex));

    if (sorted.isEmpty) return;

    final updated = <EngineLine>[];
    for (int i = 0; i < sorted.length; i++) {
      final curr = sorted[i];
      bool brilliant = false;

      if (i == 0) {
        final isSac = _isMaterialSacrifice(curr.firstMoveUci);
        final second = sorted.length > 1 ? sorted[1] : null;
        final currScore = _scoreValue(curr);
        final secondScore = second != null ? _scoreValue(second) : currScore - 200;

        // Heuristic: winning/holding advantage + (material sacrifice OR big gap over #2)
        if ((curr.mate != null && curr.mate! > 0) ||
            (isSac && currScore >= 80 && (currScore - secondScore) >= 90) ||
            (currScore >= 200 && (currScore - secondScore) >= 220)) {
          brilliant = true;
        }
      }

      updated.add(EngineLine(
        pvIndex: curr.pvIndex,
        firstMoveUci: curr.firstMoveUci,
        pvMoves: curr.pvMoves,
        cp: curr.cp,
        mate: curr.mate,
        isBrilliant: brilliant,
      ));
    }

    setState(() {
      _lines = updated;
    });
  }

  int _scoreValue(EngineLine line) {
    if (line.mate != null) {
      return line.mate! > 0 ? 10000 - line.mate! : -10000 - line.mate!;
    }
    return line.cp ?? 0;
  }

  bool _isMaterialSacrifice(String uci) {
    if (uci.length < 4) return false;
    final from = uci.substring(0, 2);
    final to = uci.substring(2, 4);
    final piece = _game.get(from);
    if (piece == null) return false;

    final movingVal = _pieceValue(piece.type);
    if (movingVal < 3) return false; // skip pawns/kings

    final target = _game.get(to);
    final capturedVal = target != null ? _pieceValue(target.type) : 0;

    // Check if the moving piece ends up hanging / captured for less
    final temp = ch.Chess.fromFEN(_game.fen);
    final moved = temp.move({
      'from': from,
      'to': to,
      if (uci.length == 5) 'promotion': uci[4],
    });
    if (!moved) return false;

    final replies = temp.moves({'verbose': true}) as List;
    for (final r in replies) {
      if (r['to'] == to) {
        if (movingVal > capturedVal) return true;
      }
    }
    return false;
  }

  int _pieceValue(ch.PieceType t) {
    switch (t) {
      case ch.PieceType.PAWN:
        return 1;
      case ch.PieceType.KNIGHT:
      case ch.PieceType.BISHOP:
        return 3;
      case ch.PieceType.ROOK:
        return 5;
      case ch.PieceType.QUEEN:
        return 9;
      default:
        return 0;
    }
  }

  int? _extractInt(String line, String key) {
    final regex = RegExp('$key (-?\\d+)');
    final match = regex.firstMatch(line);
    return match != null ? int.tryParse(match.group(1)!) : null;
  }

  void _analyzePosition() {
    if (!_engineReady || _stockfish == null) return;
    _stockfish!.stdin = 'stop';
    _pvMap.clear();
    setState(() {
      _lines = [];
      _analyzing = true;
      _statusText = 'جارٍ التحليل (عمق $_depth)...';
    });
    _stockfish!.stdin = 'position fen ${_game.fen}';
    _stockfish!.stdin = 'go depth $_depth';
  }

  void _stopAnalysis() {
    if (!_engineReady || _stockfish == null) return;
    _stockfish!.stdin = 'stop';
    setState(() {
      _analyzing = false;
      _statusText = 'متوقف';
    });
  }

  void _applyUciMove(String uci) {
    if (uci.length < 4) return;
    final from = uci.substring(0, 2);
    final to = uci.substring(2, 4);
    final promo = uci.length == 5 ? uci[4] : 'q';

    final moved = _game.move({
      'from': from,
      'to': to,
      'promotion': promo,
    });
    if (moved) {
      setState(() {
        _selectedSquare = null;
        _legalTargets = [];
      });
      _analyzePosition();
    }
  }

  void _onSquareTap(String sq) {
    if (_selectedSquare == null) {
      final piece = _game.get(sq);
      if (piece != null && piece.color == _game.turn) {
        final moves = _game.moves({'square': sq, 'verbose': true}) as List;
        setState(() {
          _selectedSquare = sq;
          _legalTargets = moves.map((m) => m['to'] as String).toList();
        });
      }
      return;
    }

    if (_selectedSquare == sq) {
      setState(() {
        _selectedSquare = null;
        _legalTargets = [];
      });
      return;
    }

    if (_legalTargets.contains(sq)) {
      _game.move({
        'from': _selectedSquare!,
        'to': sq,
        'promotion': 'q',
      });
      setState(() {
        _selectedSquare = null;
        _legalTargets = [];
      });
      _analyzePosition();
    } else {
      final piece = _game.get(sq);
      if (piece != null && piece.color == _game.turn) {
        final moves = _game.moves({'square': sq, 'verbose': true}) as List;
        setState(() {
          _selectedSquare = sq;
          _legalTargets = moves.map((m) => m['to'] as String).toList();
        });
      } else {
        setState(() {
          _selectedSquare = null;
          _legalTargets = [];
        });
      }
    }
  }

  void _showFenDialog() {
    final controller = TextEditingController(text: _game.fen);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF172C3E),
        title: const Text('إدخال FEN'),
        content: TextField(
          controller: controller,
          maxLines: 2,
          style: const TextStyle(fontSize: 13),
          decoration: const InputDecoration(
            border: OutlineInputBorder(),
            hintText: 'ضع نص FEN هنا',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء'),
          ),
          ElevatedButton(
            onPressed: () {
              final fen = controller.text.trim();
              final loaded = ch.Chess.fromFEN(fen);
              setState(() {
                _game = loaded;
                _selectedSquare = null;
                _legalTargets = [];
              });
              Navigator.pop(ctx);
              _analyzePosition();
            },
            child: const Text('تحميل'),
          ),
        ],
      ),
    );
  }

  String _pieceGlyph(ch.Piece piece) {
    final isWhite = piece.color == ch.Color.WHITE;
    switch (piece.type) {
      case ch.PieceType.KING:
        return isWhite ? '♔' : '♚';
      case ch.PieceType.QUEEN:
        return isWhite ? '♕' : '♛';
      case ch.PieceType.ROOK:
        return isWhite ? '♖' : '♜';
      case ch.PieceType.BISHOP:
        return isWhite ? '♗' : '♝';
      case ch.PieceType.KNIGHT:
        return isWhite ? '♘' : '♞';
      case ch.PieceType.PAWN:
        return isWhite ? '♙' : '♟';
      default:
        return '';
    }
  }

  @override
  void dispose() {
    _stdoutSub?.cancel();
    if (_stockfish != null) {
      _stockfish!.stdin = 'quit';
      _stockfish!.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bestLine = _lines.isNotEmpty ? _lines.first : null;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: const Color(0xFF132638),
          title: const Text('CHECKMATE! — Stockfish',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          actions: [
            IconButton(
              tooltip: 'قلب الرقعة',
              icon: const Icon(Icons.swap_vert),
              onPressed: () => setState(() => _flipBoard = !_flipBoard),
            ),
            IconButton(
              tooltip: 'إدخال FEN',
              icon: const Icon(Icons.code),
              onPressed: _showFenDialog,
            ),
            IconButton(
              tooltip: 'تراجع',
              icon: const Icon(Icons.undo),
              onPressed: () {
                if (_game.undo_move() != null) {
                  setState(() {
                    _selectedSquare = null;
                    _legalTargets = [];
                  });
                  _analyzePosition();
                }
              },
            ),
          ],
        ),
        body: Column(
          children: [
            // Compact collapsible Stockfish menu
            _buildCompactMenu(bestLine),
            const SizedBox(height: 8),
            // Chessboard with best/brilliant move arrow overlay
            Expanded(
              child: Center(
                child: AspectRatio(
                  aspectRatio: 1,
                  child: Padding(
                    padding: const EdgeInsets.all(8.0),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final size = constraints.maxWidth;
                        return Stack(
                          children: [
                            _buildBoard(),
                            if (bestLine != null)
                              IgnorePointer(
                                child: CustomPaint(
                                  size: Size(size, size),
                                  painter: _MoveArrowPainter(
                                    uci: bestLine.firstMoveUci,
                                    flipBoard: _flipBoard,
                                    color: bestLine.isBrilliant
                                        ? const Color(0xFF26C2A3)
                                        : const Color(0xFF81B64C),
                                  ),
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
            // Bottom quick action bar
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    _game.turn == ch.Color.WHITE ? 'الدور: الأبيض' : 'الدور: الأسود',
                    style: const TextStyle(fontSize: 13, color: Colors.white70),
                  ),
                  Row(
                    children: [
                      TextButton.icon(
                        onPressed: () {
                          _game.reset();
                          setState(() {});
                          _analyzePosition();
                        },
                        icon: const Icon(Icons.refresh, size: 18),
                        label: const Text('بداية جديدة'),
                      ),
                      const SizedBox(width: 6),
                      ElevatedButton.icon(
                        onPressed: bestLine != null
                            ? () => _applyUciMove(bestLine.firstMoveUci)
                            : null,
                        icon: const Icon(Icons.bolt, size: 18),
                        label: const Text('العب الأفضل'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCompactMenu(EngineLine? bestLine) {
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 10, 10, 0),
      decoration: BoxDecoration(
        color: const Color(0xFF172C3E),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: (bestLine?.isBrilliant ?? false)
              ? const Color(0xFF26C2A3)
              : Colors.white12,
        ),
      ),
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _menuExpanded = !_menuExpanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Icon(
                    _analyzing ? Icons.radar : Icons.memory,
                    size: 18,
                    color: _analyzing
                        ? const Color(0xFF26C2A3)
                        : Colors.white70,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _statusText,
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (bestLine?.isBrilliant ?? false)
                    Container(
                      margin: const EdgeInsets.symmetric(horizontal: 6),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: const Color(0xFF26C2A3),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Text(
                        '!! BRILLIANT',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: Colors.black,
                        ),
                      ),
                    ),
                  Icon(_menuExpanded ? Icons.expand_less : Icons.expand_more),
                ],
              ),
            ),
          ),
          if (_menuExpanded) ...[
            const Divider(height: 1, color: Colors.white12),
            Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                children: [
                  if (_lines.isEmpty)
                    const Text(
                      'لا توجد نقلات محللة بعد...',
                      style: TextStyle(fontSize: 12, color: Colors.white54),
                    )
                  else
                    ..._lines.map((line) {
                      return InkWell(
                        onTap: () => _applyUciMove(line.firstMoveUci),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            children: [
                              Container(
                                width: 58,
                                alignment: Alignment.center,
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: line.isBrilliant
                                      ? const Color(0xFF26C2A3)
                                      : const Color(0xFF0E1D2B),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  line.scoreLabel,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    color: line.isBrilliant
                                        ? Colors.black
                                        : Colors.white,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                line.firstMoveUci,
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                  color: Color(0xFF81B64C),
                                ),
                              ),
                              if (line.isBrilliant) ...[
                                const SizedBox(width: 6),
                                const Text(
                                  '!!',
                                  style: TextStyle(
                                    color: Color(0xFF26C2A3),
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  line.pvMoves,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 11, color: Colors.white54),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      const Text('العمق:', style: TextStyle(fontSize: 12)),
                      Expanded(
                        child: Slider(
                          value: _depth.toDouble(),
                          min: 8,
                          max: 20,
                          divisions: 12,
                          label: '$_depth',
                          onChanged: (v) => setState(() => _depth = v.round()),
                          onChangeEnd: (_) => _analyzePosition(),
                        ),
                      ),
                      Text('$_depth', style: const TextStyle(fontSize: 12)),
                      const SizedBox(width: 8),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: Icon(_analyzing ? Icons.stop : Icons.play_arrow),
                        onPressed: _analyzing ? _stopAnalysis : _analyzePosition,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBoard() {
    return GridView.builder(
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate:
          const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 8),
      itemCount: 64,
      itemBuilder: (context, index) {
        final row = index ~/ 8;
        final col = index % 8;
        final rank = _flipBoard ? row + 1 : 8 - row;
        final fileIndex = _flipBoard ? 7 - col : col;
        final sq = '${_files[fileIndex]}$rank';

        final isLight = (row + col) % 2 == 0;
        final isSelected = _selectedSquare == sq;
        final isTarget = _legalTargets.contains(sq);
        final piece = _game.get(sq);

        return GestureDetector(
          onTap: () => _onSquareTap(sq),
          child: Container(
            decoration: BoxDecoration(
              color: isSelected
                  ? const Color(0xFFF6F669)
                  : (isLight
                      ? const Color(0xFFF0D9B5)
                      : const Color(0xFFB58863)),
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (isTarget)
                  Container(
                    width: piece == null ? 14 : 38,
                    height: piece == null ? 14 : 38,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: piece == null
                          ? Colors.black26
                          : Colors.transparent,
                      border: piece != null
                          ? Border.all(color: Colors.black26, width: 4)
                          : null,
                    ),
                  ),
                if (piece != null)
                  Text(
                    _pieceGlyph(piece),
                    style: TextStyle(
                      fontSize: 32,
                      color: piece.color == ch.Color.WHITE
                          ? Colors.white
                          : Colors.black,
                      shadows: piece.color == ch.Color.WHITE
                          ? const [Shadow(color: Colors.black, blurRadius: 2)]
                          : null,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _MoveArrowPainter extends CustomPainter {
  final String uci;
  final bool flipBoard;
  final Color color;

  _MoveArrowPainter({
    required this.uci,
    required this.flipBoard,
    required this.color,
  });

  Offset _squareCenter(String sq, double cell) {
    final file = sq.codeUnitAt(0) - 'a'.codeUnitAt(0);
    final rank = int.parse(sq[1]);
    final col = flipBoard ? 7 - file : file;
    final row = flipBoard ? rank - 1 : 8 - rank;
    return Offset((col + 0.5) * cell, (row + 0.5) * cell);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (uci.length < 4) return;
    final cell = size.width / 8;
    final start = _squareCenter(uci.substring(0, 2), cell);
    final end = _squareCenter(uci.substring(2, 4), cell);

    final paint = Paint()
      ..color = color.withOpacity(0.85)
      ..strokeWidth = cell * 0.16
      ..strokeCap = StrokeCap.round;

    final angle = math.atan2(end.dy - start.dy, end.dx - start.dx);
    final lineEnd = Offset(
      end.dx - math.cos(angle) * cell * 0.25,
      end.dy - math.sin(angle) * cell * 0.25,
    );

    canvas.drawLine(start, lineEnd, paint);

    final headPath = Path()
      ..moveTo(end.dx, end.dy)
      ..lineTo(
        end.dx - math.cos(angle - math.pi / 6) * cell * 0.38,
        end.dy - math.sin(angle - math.pi / 6) * cell * 0.38,
      )
      ..lineTo(
        end.dx - math.cos(angle + math.pi / 6) * cell * 0.38,
        end.dy - math.sin(angle + math.pi / 6) * cell * 0.38,
      )
      ..close();

    canvas.drawPath(headPath, Paint()..color = color.withOpacity(0.92));
  }

  @override
  bool shouldRepaint(covariant _MoveArrowPainter oldDelegate) =>
      oldDelegate.uci != uci ||
      oldDelegate.flipBoard != flipBoard ||
      oldDelegate.color != color;
}