import std/unittest
import donkey/domain/memory/vector_literal

suite "vector_literal - pgvector-style literal helpers":

  test "buildVectorLiteral: creates valid pgvector string":
    let vec = @[0.1'f32, 0.2'f32, 0.3'f32]
    let literal = buildVectorLiteral(vec)
    check literal == "[0.1,0.2,0.3]"

  test "buildVectorLiteral: returns empty for zero vector":
    let vec = @[0.0'f32, 0.0'f32, 0.0'f32]
    let literal = buildVectorLiteral(vec)
    check literal == ""

  test "buildVectorLiteral: returns empty for empty vector":
    let vec: seq[float32] = @[]
    let literal = buildVectorLiteral(vec)
    check literal == ""

  test "parseVectorLiteral: parses valid literal":
    let vec = parseVectorLiteral("[0.1,0.2,0.3]")
    check vec.len == 3
    check abs(vec[0] - 0.1) < 0.001
    check abs(vec[1] - 0.2) < 0.001
    check abs(vec[2] - 0.3) < 0.001

  test "parseVectorLiteral: handles empty literal":
    let vec = parseVectorLiteral("")
    check vec.len == 0

  test "parseVectorLiteral: handles literal with spaces":
    let vec = parseVectorLiteral("[0.1, 0.2, 0.3]")
    check vec.len == 3
