package com.guoapp

fun main() {
    val startedAt = 1_800_000_000_000L
    val main = ProcessExit(10001, "test.app", startedAt - 100, 5, 11, 1024L, 2048L, 2345)
    fun select(vararg exits: ProcessExit) =
        lastMainProcessExit(exits.asSequence(), main.uid, main.processName, startedAt)

    check(select() == null)
    check(select(main.copy(time = 0), main.copy(time = startedAt), main.copy(time = startedAt + 1)) == null)
    check(select(main.copy(uid = 10002), main.copy(processName = "test.app:worker")) == null)
    val result = select(
        main.copy(time = startedAt - 200, pid = 3333),
        main.copy(time = startedAt - 1, processName = "other.app"),
        main,
        main.copy(time = startedAt + 1),
    )
    check(result == mapOf<String, Number>(
        "time" to startedAt - 100,
        "reason" to 5,
        "status" to 11,
        "pss" to 1024L,
        "rss" to 2048L,
        "pid" to 2345,
    ))
    var read = 0
    val detailed = main.copy(detail = { read++; "signal=11" })
    check(select(detailed, detailed.copy(time = startedAt - 101), detailed.copy(uid = 1))?.get("detail") == "signal=11")
    check(read == 1)
    check(select(main.copy(detail = { error("unavailable") })) == result)
}
