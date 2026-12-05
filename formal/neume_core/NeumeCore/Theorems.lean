import NeumeCore.Warp

namespace NeumeCore

/-- 恒等 Warp 对任意有理坐标都是全定义映射。 -/
theorem Warp.evalAt_identity (x : Coord) : Warp.evalAt .identity x = some x := rfl

/-- 左恒等复合律不需要 Warp 合法性假设。 -/
theorem Warp.compose_identity_left (warp : Warp) : Warp.compose .identity warp = warp := by
  cases warp <;> rfl

/-- 右恒等复合律不需要 Warp 合法性假设。 -/
theorem Warp.compose_identity_right (warp : Warp) : Warp.compose warp .identity = warp := by
  cases warp <;> rfl

theorem Warp.invert_identity : Warp.invert .identity = .identity := rfl

/-- 恒等 Warp 的区间传输就是原区间。 -/
theorem Warp.mapInterval_identity (start stop : Coord) (h : start ≤ stop) :
    Warp.mapInterval .identity start stop = .ok (.ok (start, stop)) := by
  have notReversed : ¬ stop < start := Rat.not_lt.mpr h
  simp [Warp.mapInterval, notReversed]

/-- 一段映射在旧起点处必取新起点；合法 Warp 仍需另行满足 `Piece.Valid`。 -/
theorem Piece.eval_oldStart (p : Piece) : p.eval p.oldStart = p.newStart := by
  simp [Piece.eval, Rat.sub_self, Rat.div_def, Rat.zero_mul, Rat.add_zero]

/-- 反解在新起点处必取旧起点。 -/
theorem Piece.evalInverse_newStart (p : Piece) : p.evalInverse p.newStart = p.oldStart := by
  simp [Piece.evalInverse, Rat.sub_self, Rat.div_def, Rat.zero_mul, Rat.add_zero]

private def tangentInner : Warp := .pieces [{
  oldStart := 0, oldStop := 1, newStart := 0, newStop := 1
}]

private def tangentOuter : Warp := .pieces [{
  oldStart := 1, oldStop := 2, newStart := 10, newStop := 20
}]

/--
Tamale 复合不是普通点式函数复合：定义域交集只有点 `1` 时，整个复合结果为空。
这条具体定理钉死 `lo < hi`，防止未来重构误改成 `lo ≤ hi`。
-/
theorem compose_drops_zero_length_tangent :
    Warp.compose tangentOuter tangentInner = .pieces [] := by native_decide

/-- 因而普通点式复合本可定义的相切点，在 Tamale 语义下仍未定义。 -/
theorem tangent_point_is_undefined :
    Warp.evalAt (Warp.compose tangentOuter tangentInner) 1 = none := by native_decide

end NeumeCore
