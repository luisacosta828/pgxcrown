import std/[os, osproc, strutils, unittest]
import ../src/pgxcrown/tool/test_engine/oci_driver

suite "OCI driver version & pull helpers":
  test "parsePgVersion accepts supported versions and latest":
    for v in SupportedPgVersions:
      check parsePgVersion($v) == v
    check parsePgVersion("latest") == LatestPgVersion
    check parsePgVersion(" 16 ") == 16
    check parsePgVersion("13") == -1
    check parsePgVersion("foo") == -1

  test "parsePgVersionList handles all, comma lists, deduplication, defaults, and invalid with --all":
    check parsePgVersionList("", true) == @[14, 15, 16, 17, 18]
    check parsePgVersionList("all", false) == @[14, 15, 16, 17, 18]
    check parsePgVersionList("14, 18, 14, latest", false) == @[14, 18]
    check parsePgVersionList("16", true) == @[14, 15, 16, 17, 18]
    check parsePgVersionList("", false, defaultVersion = 17) == @[17]
    expect(ValueError):
      discard parsePgVersionList("13", false)
    expect(ValueError):
      discard parsePgVersionList("99", true)
    expect(ValueError):
      discard parsePgVersionList(" , , ", false)

  test "resolvePullImageRepo prefers custom env and defaults to GHCR":
    check resolvePullImageRepo("") == DefaultRegistryImageRepo
    check resolvePullImageRepo("   ") == DefaultRegistryImageRepo
    check resolvePullImageRepo("  my.registry/org/pgxcrown  ") == "my.registry/org/pgxcrown"

  test "validateImageRepo accepts valid repos and rejects option injection or bad syntax":
    check validateImageRepo("pgxcrown") == "pgxcrown"
    check validateImageRepo("  ghcr.io/luisacosta828/pgxcrown  ") == "ghcr.io/luisacosta828/pgxcrown"
    check validateImageRepo("localhost:5000/org/pgxcrown") == "localhost:5000/org/pgxcrown"
    check validateImageRepo("127.0.0.1:5000/pgxcrown") == "127.0.0.1:5000/pgxcrown"

    for badRepo in [
      "",
      "   ",
      "-foo",
      "--all-tags",
      "ghcr.io/org/pgxcrown:18",
      "pgxcrown:latest",
      "ghcr.io/org/pgxcrown@sha256:abc",
      "ghcr.io/org/bad repo",
      "ghcr.io/org/bad\nrepo",
      "ghcr.io/org/bad\0repo",
      "/leading/slash",
      "trailing/slash/",
      "double//slash",
      "localhost:abc/pgxcrown",
      "localhost:/pgxcrown"
    ]:
      expect(ValueError):
        discard validateImageRepo(badRepo)

  test "validateReleaseTag normalizes v prefix and rejects empty, option injection, and invalid chars":
    check validateReleaseTag("0.34.0") == "0.34.0"
    check validateReleaseTag("v0.34.0") == "0.34.0"
    check validateReleaseTag("  V0.34.0-rc1  ") == "0.34.0-rc1"
    check validateReleaseTag("2026_01.1") == "2026_01.1"

    for badTag in [
      "",
      "   ",
      "v",
      "V",
      " v ",
      "-0.34.0",
      "v-0.34.0",
      ".0.34.0",
      "0.34.0:bad",
      "0.34.0@sha256",
      "0.34.0/extra",
      "0.34.0\\extra",
      "0.34.0 bad",
      "0.34.0\n",
      "0.34.0\0",
      "0.34.0+meta"
    ]:
      expect(ValueError):
        discard validateReleaseTag(badTag)

  test "formatPullImageTag formats rolling and pinned release tags and rejects invalid inputs":
    let repo = DefaultRegistryImageRepo
    check formatPullImageTag(repo, 18) == "ghcr.io/luisacosta828/pgxcrown:18"
    check formatPullImageTag(repo, 16, "0.34.0") == "ghcr.io/luisacosta828/pgxcrown:16-0.34.0"
    check formatPullImageTag(repo, 16, "v0.34.0") == "ghcr.io/luisacosta828/pgxcrown:16-0.34.0"
    check formatPullImageTag(repo, 14, "  ") == "ghcr.io/luisacosta828/pgxcrown:14"

    expect(ValueError):
      discard formatPullImageTag(repo, 18, "v")
    expect(ValueError):
      discard formatPullImageTag("-bad", 18)
    expect(ValueError):
      discard formatPullImageTag(repo, 18, "0.34.0:evil")

  test "pullPgxcrownImages honors :latest isolation on --release, checks docker tag errors, and enforces --build rules":
    when not defined(windows):
      let tmpDir = getTempDir() / ("pgx_oci_mock_" & $getCurrentProcessId())
      if dirExists(tmpDir): removeDir(tmpDir)
      createDir(tmpDir)
      defer:
        if dirExists(tmpDir): removeDir(tmpDir)

      let logPath = tmpDir / "docker.log"
      let failTagFlag = tmpDir / "fail_tag"
      let fakeDocker = tmpDir / "docker"
      writeFile(fakeDocker,
        "#!/bin/sh\n" &
        "echo \"$*\" >> " & quoteShell(logPath) & "\n" &
        "if [ \"$1\" = \"tag\" ] && [ -f " & quoteShell(failTagFlag) & " ]; then\n" &
        "  echo \"simulated tag failure\" >&2\n" &
        "  exit 1\n" &
        "fi\n" &
        "if [ \"$1\" = \"images\" ] && [ \"$2\" = \"-q\" ]; then\n" &
        "  echo \"\"\n" &
        "  exit 0\n" &
        "fi\n" &
        "exit 0\n"
      )
      doAssert execCmd("chmod +x " & quoteShell(fakeDocker)) == 0
      let drv = DockerDriver(binaryPath: fakeDocker)

      let prevImgEnv = getEnv("PGXCROWN_IMAGE", "")
      let hadImgEnv = existsEnv("PGXCROWN_IMAGE")
      delEnv("PGXCROWN_IMAGE")
      defer:
        if hadImgEnv: putEnv("PGXCROWN_IMAGE", prevImgEnv)
        else: delEnv("PGXCROWN_IMAGE")

      # 1. Rolling pull of LatestPgVersion tags :latest
      if fileExists(logPath): removeFile(logPath)
      check drv.pullPgxcrownImages(@[LatestPgVersion])
      let rollingLog = readFile(logPath)
      check ("pull " & DefaultRegistryImageRepo & ":18") in rollingLog
      check ("tag " & DefaultRegistryImageRepo & ":18 " & DefaultRegistryImageRepo & ":latest") in rollingLog

      # 2. Pinned --release pull retags :18-0.34.0 -> :18, and MUST NOT overwrite :latest
      removeFile(logPath)
      check drv.pullPgxcrownImages(@[LatestPgVersion], releaseTag = "v0.34.0")
      let pinnedLog = readFile(logPath)
      check ("pull " & DefaultRegistryImageRepo & ":18-0.34.0") in pinnedLog
      check ("tag " & DefaultRegistryImageRepo & ":18-0.34.0 " & DefaultRegistryImageRepo & ":18") in pinnedLog
      check ":latest" notin pinnedLog

      # 3. docker tag failure marks pull as failed
      writeFile(failTagFlag, "1")
      check not drv.pullPgxcrownImages(@[LatestPgVersion], releaseTag = "0.34.0")
      check not drv.pullPgxcrownImages(@[LatestPgVersion])
      removeFile(failTagFlag)

      # 4. --build rejects --release, rejects PGXCROWN_IMAGE hijack, and honors explicit --image
      check not drv.pullPgxcrownImages(@[18], releaseTag = "0.34.0", buildLocal = true)

      let fakeRepo = tmpDir / "fake_repo"
      createDir(fakeRepo / "docker")
      writeFile(fakeRepo / "pgxcrown.nimble", "version = \"0.34.0\"\n")
      writeFile(fakeRepo / "docker" / "Dockerfile", "FROM scratch\n")
      let prevDockerDir = getEnv("PGXCROWN_DOCKER_DIR", "")
      let hadDockerDir = existsEnv("PGXCROWN_DOCKER_DIR")
      putEnv("PGXCROWN_DOCKER_DIR", fakeRepo / "docker")
      defer:
        if hadDockerDir: putEnv("PGXCROWN_DOCKER_DIR", prevDockerDir)
        else: delEnv("PGXCROWN_DOCKER_DIR")

      removeFile(logPath)
      putEnv("PGXCROWN_IMAGE", "ghcr.io/should/not-hijack")
      check drv.pullPgxcrownImages(@[18], buildLocal = true)
      let buildDefaultLog = readFile(logPath)
      check "--tag pgxcrown:18" in buildDefaultLog
      check "tag pgxcrown:18 pgxcrown:latest" in buildDefaultLog
      check "should/not-hijack" notin buildDefaultLog

      removeFile(logPath)
      check drv.pullPgxcrownImages(@[18], buildLocal = true, repoOverride = "custom.local/pgxcrown")
      let buildOverrideLog = readFile(logPath)
      check "--tag custom.local/pgxcrown:18" in buildOverrideLog
      check "tag custom.local/pgxcrown:18 custom.local/pgxcrown:latest" in buildOverrideLog
