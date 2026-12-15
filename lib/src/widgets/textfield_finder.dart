import 'package:flutter/material.dart' show InputDecorator;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'occlusion_models.dart';

class TextFieldFinder {
  static const int _elementClimbCap = 12;

  static const int _renderClimbCap = 24;

  static const int _decoratorClimbCap = 48;

  final Expando<_DecorationMemo> _decorations = Expando<_DecorationMemo>();

  Object? _descendants;
  List<EditableTextState> _states = const <EditableTextState>[];

  final Map<FocusNode, _Memo> _memo = <FocusNode, _Memo>{};
  int _generation = 0;

  @visibleForTesting
  int rebuilds = 0;

  @visibleForTesting
  int climbs = 0;

  @visibleForTesting
  int fallbacks = 0;

  List<Rect> collect() {
    _checkPhase();
    final rootLayer = _rootLayer();
    if (rootLayer == null) return const <Rect>[];
    _refresh();
    final out = <Rect>[];
    for (final st in _states) {
      final r = _currentBox(st, rootLayer);
      if (r != null) out.add(r);
    }
    return out;
  }

  static Layer? _rootLayer() {
    for (final view in RendererBinding.instance.renderViews) {
      // ignore: invalid_use_of_protected_member
      final layer = view.layer;
      return layer != null && layer.attached ? layer : null;
    }
    return null;
  }

  void _checkPhase() {
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase != SchedulerPhase.idle &&
        phase != SchedulerPhase.postFrameCallbacks) {
      throw StateError('TextFieldFinder called during $phase');
    }
  }

  void _refresh() {
    final nodes = FocusManager.instance.rootScope.descendants;
    if (identical(nodes, _descendants) && _states.every((st) => st.mounted)) {
      return;
    }
    _descendants = nodes;
    rebuilds++;
    _generation++;
    final states = <EditableTextState>[];
    for (final node in nodes) {
      final ctx = node.context;
      if (ctx is! Element || !ctx.mounted) continue;
      var m = _memo[node];
      if (m == null ||
          !identical(m.context, ctx) ||
          m.state?.mounted == false) {
        climbs++;
        m = _Memo(ctx, _editableStateOf(ctx));
        _memo[node] = m;
      }
      m.generation = _generation;
      final st = m.state;
      if (st != null) states.add(st);
    }
    if (_memo.length > 2 * nodes.length + 64) {
      _memo.removeWhere((_, m) => m.generation != _generation);
    }
    _states = states;
  }

  static EditableTextState? _editableStateOf(Element ctx) {
    EditableTextState? state;
    var steps = 0;
    ctx.visitAncestorElements((e) {
      if (e is StatefulElement && e.state is EditableTextState) {
        state = e.state as EditableTextState;
        return false;
      }
      return ++steps < _elementClimbCap;
    });
    return state;
  }

  Rect? _currentBox(EditableTextState st, Layer rootLayer) {
    if (!st.mounted) return null;
    // ignore: invalid_use_of_visible_for_testing_member
    if (st.selectionOverlay?.magnifierExists ?? false) {
      throw const ShownInMagnifier();
    }
    final RenderEditable re;
    try {
      re = st.renderEditable;
    } catch (_) {
      return null;
    }
    if (!re.attached) return null;
    final r = _boxOf(st, re, rootLayer);
    return r == null || r.isEmpty ? null : r;
  }

  Rect? _boxOf(EditableTextState st, RenderEditable re, Layer rootLayer) {
    RenderLeaderLayer? leaderRo;
    RenderBox? decorator;
    RenderObject? p = re.parent;
    for (var k = 0; p != null && k < _renderClimbCap; k++) {
      if (p is RenderLeaderLayer) {
        leaderRo ??= p;
      } else if (p is SlottedContainerRenderObjectMixin) {
        final RenderObject slotted = p;
        if (slotted is RenderBox && _isDecorationOf(st, slotted)) {
          decorator = slotted;
        }
        break;
      }
      p = p.parent;
    }
    if (leaderRo == null) {
      fallbacks++;
      ShownFromSnapshot.check(st.context);
      return _fallbackBox(re, decorator ?? re);
    }
    final leader = leaderRo.link.leader;
    final chain = <ContainerLayer>[];
    if (leader != null && leader.attached) {
      for (ContainerLayer? l = leader; l != null; l = l.parent) {
        chain.add(l);
      }
    }
    if (leader == null || !identical(chain.lastOrNull, rootLayer)) {
      ShownFromSnapshot.check(st.context);
      return null;
    }
    final m = Matrix4.identity();
    Rect? clip;
    for (var i = chain.length - 1; i > 0; i--) {
      final parent = chain[i];
      parent.applyTransform(chain[i - 1], m);
      final c = _clipOf(parent);
      if (c != null) {
        final g = MatrixUtils.transformRect(m, c);
        clip = clip == null ? g : clip.intersect(g);
      }
    }
    leader.applyTransform(null, m);
    final up = decorator == null
        ? null
        : Matrix4.tryInvert(leaderRo.getTransformTo(decorator));
    if (up == null) decorator = null;
    m.multiply(up ?? re.getTransformTo(leaderRo));
    final RenderBox box = decorator ?? re;
    var r = MatrixUtils.transformRect(m, Offset.zero & box.size);
    if (clip != null) r = r.intersect(clip);
    return r;
  }

  bool _isDecorationOf(EditableTextState st, RenderObject slotted) {
    final memo = _decorations[st];
    if (memo != null && identical(memo.slotted, slotted)) return memo.matches;
    RenderObject? firstSlotted;
    var underDecorator = false;
    var steps = 0;
    st.context.visitAncestorElements((e) {
      if (e.widget is InputDecorator) {
        underDecorator = true;
        return false;
      }
      if (firstSlotted == null &&
          e is RenderObjectElement &&
          e.renderObject is SlottedContainerRenderObjectMixin) {
        firstSlotted = e.renderObject;
      }
      return ++steps < _decoratorClimbCap;
    });
    final matches = underDecorator && identical(firstSlotted, slotted);
    _decorations[st] = _DecorationMemo(slotted, matches);
    return matches;
  }

  static Rect? _clipOf(Layer l) {
    if (l is ClipRectLayer) return l.clipRect;
    if (l is ClipRRectLayer) return l.clipRRect?.outerRect;
    if (l is ClipPathLayer) return l.clipPath?.getBounds();
    return null;
  }

  static bool _hidesFromSemanticsOnly(RenderObject n) =>
      n is RenderExcludeSemantics ||
      n is RenderSemanticsAnnotations ||
      n is RenderIgnorePointer ||
      n is RenderAbsorbPointer ||
      n is RenderSliverIgnorePointer;

  static Rect? _fallbackBox(RenderEditable re, RenderBox target) {
    final chain = <RenderObject>[re];
    RenderObject child = re;
    for (var parent = re.parent; parent != null; parent = parent.parent) {
      if (!_hidesFromSemanticsOnly(parent)) {
        var listed = false;
        final c0 = child;
        parent.visitChildrenForSemantics((c) {
          if (identical(c, c0)) listed = true;
        });
        if (!listed) return null;
      }
      chain.add(parent);
      child = parent;
    }
    final stop = chain.indexOf(target);
    final m = Matrix4.identity();
    Rect? clip;
    for (var i = chain.length - 1; i > stop; i--) {
      final p = chain[i];
      final c = chain[i - 1];
      final pc = p.describeApproximatePaintClip(c);
      if (pc != null) {
        final g = MatrixUtils.transformRect(m, pc);
        clip = clip == null ? g : clip.intersect(g);
      }
      p.applyPaintTransform(c, m);
    }
    var r = MatrixUtils.transformRect(m, Offset.zero & target.size);
    if (clip != null) r = r.intersect(clip);
    return r;
  }
}

class ShownInMagnifier implements Exception {
  const ShownInMagnifier();
}

class _DecorationMemo {
  _DecorationMemo(this.slotted, this.matches);
  final RenderObject slotted;
  final bool matches;
}

class _Memo {
  _Memo(this.context, this.state);
  final Element context;
  final EditableTextState? state;
  int generation = 0;
}
