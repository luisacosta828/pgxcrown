import std/[os, osproc, strutils]

const
  SupportedPgVersions* = [14, 15, 16, 17, 18]
  LatestPgVersion* = SupportedPgVersions[^1] # 18 (latest)
  DefaultLocalImageRepo* = "pgxcrown"
  DefaultRegistryImageRepo* = "ghcr.io/luisacosta828/pgxcrown"
  CompileTimeRepoRoot = currentSourcePath.parentDir.parentDir.parentDir.parentDir.parentDir

type
  DockerDriver* = object
    binaryPath*: string

proc parsePgVersion*(verStr: string): int =
  let s = verStr.toLowerAscii.strip
  if s == "latest":
    return LatestPgVersion
  try:
    let v = parseInt(s)
    if v in SupportedPgVersions:
      return v
    else:
      return -1
  except ValueError:
    return -1

proc parsePgVersionList*(pgVersionStr: string, allVersions: bool, defaultVersion: int = LatestPgVersion): seq[int] =
  ## Parses `--pg` / `--all` selectors into a deduplicated ordered list of PostgreSQL major versions.
  let cleaned = pgVersionStr.strip()
  if allVersions and cleaned.len == 0:
    return @SupportedPgVersions
  if cleaned.len == 0:
    return @[defaultVersion]
  result = @[]
  for part in cleaned.split(','):
    let item = part.strip().toLowerAscii()
    if item.len == 0: continue
    if item == "all":
      for v in SupportedPgVersions:
        if v notin result:
          result.add v
    else:
      let v = parsePgVersion(item)
      if v == -1:
        raise newException(ValueError, "Unsupported PostgreSQL version: '" & part.strip() & "'. Supported versions: " & $SupportedPgVersions)
      if v notin result:
        result.add v
  if result.len == 0:
    raise newException(ValueError, "Empty '--pg' version argument.")
  if allVersions:
    return @SupportedPgVersions

proc validateImageRepo*(repo: string): string =
  ## Validates a container image repository name, rejecting empty strings, leading '-'
  ## (Docker CLI option injection), whitespace, control/NUL chars, '@', or embedded ':tag'.
  for ch in repo:
    if ord(ch) < 32 or ord(ch) == 127:
      raise newException(ValueError, "Invalid container image repository: contains control characters.")
  let s = repo.strip(chars = {' '})
  if s.len == 0:
    raise newException(ValueError, "Container image repository cannot be empty.")
  if s[0] == '-':
    raise newException(ValueError, "Invalid container image repository '" & s & "': cannot start with '-'.")
  if s[0] == '/' or s[^1] == '/' or "//" in s:
    raise newException(ValueError, "Invalid container image repository '" & s & "': malformed path separator.")
  for ch in s:
    if ch in {' ', '\t', '\r', '\n'}:
      raise newException(ValueError, "Invalid container image repository: contains whitespace.")
    if ch == '@':
      raise newException(ValueError, "Invalid container image repository '" & s & "': digests ('@') are not allowed.")
    if ch notin {'a'..'z', 'A'..'Z', '0'..'9', '.', '_', '-', '/', ':'}:
      raise newException(ValueError, "Invalid character '" & ch & "' in container image repository '" & s & "'.")
  let slashIdx = s.rfind('/')
  let lastSeg = if slashIdx >= 0: s[slashIdx + 1 .. ^1] else: s
  if ':' in lastSeg:
    raise newException(ValueError, "Container image repository '" & s & "' must not include a tag (':').")
  if ':' in s:
    let firstSlash = s.find('/')
    let hostSeg = if firstSlash >= 0: s[0 ..< firstSlash] else: s
    let colonCount = s.count(':')
    if colonCount > 1 or ':' notin hostSeg:
      raise newException(ValueError, "Invalid ':' placement in container image repository '" & s & "'.")
    let portStr = hostSeg.split(':', maxsplit = 1)[1]
    if portStr.len == 0:
      raise newException(ValueError, "Empty port in container image repository '" & s & "'.")
    for ch in portStr:
      if ch notin {'0'..'9'}:
        raise newException(ValueError, "Non-numeric port in container image repository '" & s & "'.")
  return s

proc validateReleaseTag*(releaseTag: string): string =
  ## Validates and normalizes a pinned release tag (e.g. '0.34.0' or 'v0.34.0'),
  ## rejecting empty/prefix-only tags, leading '-', whitespace, control chars, or ':', '@', '/'.
  for ch in releaseTag:
    if ord(ch) < 32 or ord(ch) == 127:
      raise newException(ValueError, "Invalid release tag: contains control characters.")
  var cleanTag = releaseTag.strip(chars = {' '})
  if cleanTag.len > 0 and (cleanTag[0] == 'v' or cleanTag[0] == 'V'):
    cleanTag = cleanTag[1..^1]
  if cleanTag.len == 0:
    raise newException(ValueError, "Release tag cannot be empty (example: '0.34.0' or 'v0.34.0').")
  if cleanTag.len > 120:
    raise newException(ValueError, "Release tag exceeds maximum allowed length (120 characters).")
  if cleanTag[0] in {'-', '.'}:
    raise newException(ValueError, "Invalid release tag '" & releaseTag.strip() & "': cannot start with '-' or '.'.")
  for ch in cleanTag:
    if ch in {' ', '\t', '\r', '\n'}:
      raise newException(ValueError, "Invalid release tag: contains whitespace.")
    if ch in {':', '@', '/', '\\'}:
      raise newException(ValueError, "Invalid release tag '" & releaseTag.strip() & "': cannot contain '" & ch & "'.")
    if ch notin {'a'..'z', 'A'..'Z', '0'..'9', '.', '_', '-'}:
      raise newException(ValueError, "Invalid character '" & ch & "' in release tag '" & releaseTag.strip() & "'.")
  return cleanTag

proc resolvePullImageRepo*(customImageEnv: string = ""): string =
  ## Resolves the container registry repository used by `pgxtool pull`.
  let custom = customImageEnv.strip()
  if custom.len > 0: custom else: DefaultRegistryImageRepo

proc formatPullImageTag*(repo: string, pgVersion: int, releaseTag: string = ""): string =
  ## Builds either `<repo>:<pgVersion>` (rolling) or `<repo>:<pgVersion>-<release>` (pinned).
  let cleanRepo = validateImageRepo(repo)
  for ch in releaseTag:
    if ord(ch) < 32 or ord(ch) == 127:
      raise newException(ValueError, "Invalid release tag: contains control characters.")
  if releaseTag.strip(chars = {' '}).len == 0:
    cleanRepo & ":" & $pgVersion
  else:
    let cleanTag = validateReleaseTag(releaseTag)
    cleanRepo & ":" & $pgVersion & "-" & cleanTag

proc detectHostPgVersion*(): int =
  let p = findExe("pg_config")
  if p.len > 0:
    let (output, code) = execCmdEx(quoteShell(p) & " --version")
    if code == 0:
      for part in output.splitWhitespace():
        let dotParts = part.split('.')
        if dotParts.len > 0:
          try:
            let v = parseInt(dotParts[0])
            if v in SupportedPgVersions:
              return v
          except ValueError:
            discard
  return LatestPgVersion

proc isInsideContainer*(): bool =
  ## Returns true when running inside a Linux container.
  fileExists("/.dockerenv") or getEnv("container", "").len > 0

proc tryDetectDockerEngine*(driver: var DockerDriver): bool =
  ## Attempts to locate a usable Docker CLI and reachable daemon without aborting.
  let dockerExe = findExe("docker")
  if dockerExe.len == 0:
    return false
  let (_, code) = execCmdEx(quoteShell(dockerExe) & " ps")
  if code != 0:
    return false
  driver = DockerDriver(binaryPath: dockerExe)
  return true

proc detectDockerEngine*(): DockerDriver =
  var driver: DockerDriver
  if tryDetectDockerEngine(driver):
    return driver
  let dockerExe = findExe("docker")
  if dockerExe.len == 0:
    quit("❌ [DOCKER NOT FOUND] Docker is required to run isolated container tests.\nPlease install Docker or start the Docker service.")
  quit("❌ [DOCKER ERROR] Docker daemon is not running or current user lacks permissions.\nPlease start Docker (e.g. 'sudo systemctl start docker' or check user groups).")

proc execCmdRaw*(docker: DockerDriver, cmdArgs: string): (string, int) =
  let fullCmd = quoteShell(docker.binaryPath) & " " & cmdArgs
  return execCmdEx(fullCmd)

proc execCmdLive*(docker: DockerDriver, cmdArgs: string): int =
  let fullCmd = quoteShell(docker.binaryPath) & " " & cmdArgs
  return execCmd(fullCmd)

proc getPgxcrownImageRepo*(): string {.inline.} =
  let custom = getEnv("PGXCROWN_IMAGE", "").strip()
  if custom.len > 0: custom else: DefaultLocalImageRepo

proc getCanonicalImageTag*(pgVersion: int): string {.inline.} =
  getPgxcrownImageRepo() & ":" & $pgVersion

proc isImagePresent*(docker: DockerDriver, imageTag: string): bool =
  let (output, exitCode) = docker.execCmdRaw("images -q " & quoteShell(imageTag))
  return exitCode == 0 and output.strip.len > 0

proc isValidPgxcrownRepoDir(repoDir: string): bool {.inline.} =
  repoDir.len > 0 and
    fileExists(repoDir / "docker" / "Dockerfile") and
    fileExists(repoDir / "pgxcrown.nimble")

proc walkUpForDockerDir(startDir: string): string =
  var cur = startDir
  while cur.len > 0:
    if isValidPgxcrownRepoDir(cur):
      return cur / "docker"
    let parent = cur.parentDir
    if parent == cur:
      break
    cur = parent
  return ""

proc findPgxcrownDockerDir*(): string =
  ## Locates pgxcrown's docker/ directory from env, cwd, executable location, or build root.
  let envDockerDir = getEnv("PGXCROWN_DOCKER_DIR", "").strip()
  if envDockerDir.len > 0 and fileExists(envDockerDir / "Dockerfile") and fileExists(envDockerDir.parentDir / "pgxcrown.nimble"):
    return envDockerDir

  result = walkUpForDockerDir(getCurrentDir())
  if result.len > 0: return

  let appExe = getAppFilename()
  if appExe.len > 0:
    result = walkUpForDockerDir(appExe.parentDir)
    if result.len > 0: return
    when not defined(windows):
      var resolved = appExe
      var hops = 0
      while resolved.len > 0 and hops < 8 and symlinkExists(resolved):
        inc hops
        try:
          let target = expandSymlink(resolved)
          resolved = if target.isAbsolute: target else: resolved.parentDir / target
        except OSError:
          break
      if resolved != appExe and resolved.len > 0:
        result = walkUpForDockerDir(resolved.parentDir)
        if result.len > 0: return

  if isValidPgxcrownRepoDir(CompileTimeRepoRoot):
    return CompileTimeRepoRoot / "docker"
  return ""

proc buildPgxcrownImage*(
  docker: DockerDriver,
  pgVersion: int,
  dockerDir: string,
  repoOverride: string = "",
  isExplicitBuild: bool = false
): bool =
  ## Builds `<repo>:<pgVersion>` locally using docker/Dockerfile from the repository root.
  var targetRepo: string
  try:
    if repoOverride.strip().len > 0:
      targetRepo = validateImageRepo(repoOverride)
    elif isExplicitBuild:
      targetRepo = DefaultLocalImageRepo
    else:
      targetRepo = validateImageRepo(getPgxcrownImageRepo())
  except ValueError as e:
    echo "❌ ", e.msg
    return false

  let imageTag = targetRepo & ":" & $pgVersion
  let dockerfile = dockerDir / "Dockerfile"
  let repoRoot = dockerDir.parentDir
  if isExplicitBuild:
    echo "🏗️  [DOCKER BUILD] Building image '", imageTag, "' from ", dockerDir, "..."
  else:
    echo "🏗️  [DOCKER BUILD] Image '", imageTag, "' not found locally; building from ", dockerDir, "..."
  let buildArgs = "build --file " & quoteShell(dockerfile) &
                  " --build-arg " & quoteShell("PG_TAG=" & $pgVersion) &
                  " --tag " & quoteShell(imageTag) &
                  " " & quoteShell(repoRoot)
  if docker.execCmdLive(buildArgs) != 0:
    echo "❌ Failed to build Docker image '", imageTag, "' from ", dockerfile
    return false
  if pgVersion == LatestPgVersion:
    let (tagOut, tagCode) = docker.execCmdRaw("tag " & quoteShell(imageTag) & " " & quoteShell(targetRepo & ":latest"))
    if tagCode != 0:
      echo "❌ Failed to tag Docker image '", imageTag, "' as '", targetRepo, ":latest': ", tagOut.strip()
      return false
  return true

proc pullImage*(docker: DockerDriver, imageTag: string): bool =
  echo "📥 [DOCKER PULL] Pulling container image '", imageTag, "'..."
  let (output, exitCode) = docker.execCmdRaw("pull " & quoteShell(imageTag))
  if exitCode != 0:
    echo "❌ Failed to pull Docker image '", imageTag, "': ", output
    return false
  return true

proc pullImageLive*(docker: DockerDriver, imageTag: string): bool =
  ## Pulls a container image streaming Docker layer progress directly to the terminal.
  echo "📥 [DOCKER PULL] Pulling container image '", imageTag, "'..."
  if docker.execCmdLive("pull " & quoteShell(imageTag)) != 0:
    echo "❌ Failed to pull Docker image '", imageTag, "'"
    return false
  return true

proc pullPgxcrownImages*(
  docker: DockerDriver,
  targetVersions: seq[int],
  releaseTag: string = "",
  buildLocal: bool = false,
  repoOverride: string = ""
): bool =
  ## Refreshes pgxcrown PostgreSQL sandbox images from GHCR (or rebuilds locally with `--build`).
  if targetVersions.len == 0:
    echo "❌ No PostgreSQL versions selected."
    return false

  var results: seq[(int, bool)] = @[]
  var allOk = true
  let customEnv = getEnv("PGXCROWN_IMAGE", "").strip()
  let customOverride = repoOverride.strip()

  if buildLocal:
    if releaseTag.strip().len > 0:
      echo "❌ Cannot combine '--build' with '--release'/'--tag'. Omit '--build' to pull a pinned release, or omit '--release' to rebuild local images."
      return false
    var buildRepo = DefaultLocalImageRepo
    if customOverride.len > 0:
      try:
        buildRepo = validateImageRepo(customOverride)
      except ValueError as e:
        echo "❌ ", e.msg
        return false
    let dockerDir = findPgxcrownDockerDir()
    if dockerDir.len == 0:
      echo "❌ Cannot locate docker/Dockerfile; omit --build to pull prebuilt GHCR images."
      return false
    var anyOk = false
    for ver in targetVersions:
      let ok = docker.buildPgxcrownImage(ver, dockerDir, repoOverride = buildRepo, isExplicitBuild = true)
      results.add((ver, ok))
      if ok:
        anyOk = true
      else:
        allOk = false
    if anyOk and customEnv.len == 0 and customOverride.len > 0 and
        buildRepo != DefaultLocalImageRepo and buildRepo != DefaultRegistryImageRepo:
      echo "ℹ️  Note: to run tests against '", buildRepo, "', set: PGXCROWN_IMAGE=", buildRepo, " pgxtool test <project>"
  else:
    var repo: string
    var cleanRelease = ""
    try:
      repo = validateImageRepo(if customOverride.len > 0: customOverride else: resolvePullImageRepo(customEnv))
      if releaseTag.len > 0 and releaseTag.strip(chars = {' '}).len > 0:
        cleanRelease = validateReleaseTag(releaseTag)
      else:
        for ch in releaseTag:
          if ord(ch) < 32 or ord(ch) == 127:
            raise newException(ValueError, "Invalid release tag: contains control characters.")
    except ValueError as e:
      echo "❌ ", e.msg
      return false

    var anyOk = false
    for ver in targetVersions:
      let pullTag = formatPullImageTag(repo, ver, cleanRelease)
      var ok = docker.pullImageLive(pullTag)
      if ok:
        let rollingTag = repo & ":" & $ver
        if cleanRelease.len > 0:
          let (tagOut, tagCode) = docker.execCmdRaw("tag " & quoteShell(pullTag) & " " & quoteShell(rollingTag))
          if tagCode != 0:
            echo "❌ Failed to tag Docker image '", pullTag, "' as '", rollingTag, "': ", tagOut.strip()
            ok = false
        elif ver == LatestPgVersion:
          let (tagOut, tagCode) = docker.execCmdRaw("tag " & quoteShell(rollingTag) & " " & quoteShell(repo & ":latest"))
          if tagCode != 0:
            echo "❌ Failed to tag Docker image '", rollingTag, "' as '", repo, ":latest': ", tagOut.strip()
            ok = false
        if ok:
          anyOk = true
          if customEnv.len == 0 and repo == DefaultRegistryImageRepo and
              docker.isImagePresent(DefaultLocalImageRepo & ":" & $ver):
            echo "⚠️  Note: local image '", DefaultLocalImageRepo, ":", ver,
                 "' exists and takes precedence over GHCR in 'pgxtool test'. " &
                 "Remove it ('docker rmi ", DefaultLocalImageRepo, ":", ver,
                 "'), set PGXCROWN_IMAGE=", DefaultRegistryImageRepo,
                 ", or run 'pgxtool pull --build' inside the repo."
      results.add((ver, ok))
      if not ok:
        allOk = false
    if anyOk and customEnv.len == 0 and customOverride.len > 0 and
        repo != DefaultRegistryImageRepo and repo != DefaultLocalImageRepo:
      echo "ℹ️  Note: to run tests against '", repo, "', set: PGXCROWN_IMAGE=", repo, " pgxtool test <project>"

  if targetVersions.len > 1:
    let actionLabel = if buildLocal: "BUILT" else: "PULLED"
    echo "\n================== IMAGE REFRESH SUMMARY =================="
    for (ver, ok) in results:
      let status = if ok: "✅ " & actionLabel else: "❌ FAILED"
      echo "  • PostgreSQL ", ver, ": ", status
    echo "==========================================================="
  return allOk

proc resolveImageRepo*(docker: DockerDriver, pgVersion: int): string =
  let custom = getEnv("PGXCROWN_IMAGE", "").strip()
  if custom.len > 0:
    return custom
  if docker.isImagePresent(DefaultLocalImageRepo & ":" & $pgVersion):
    return DefaultLocalImageRepo
  if docker.isImagePresent(DefaultRegistryImageRepo & ":" & $pgVersion):
    return DefaultRegistryImageRepo
  if findPgxcrownDockerDir().len > 0:
    return DefaultLocalImageRepo
  return DefaultRegistryImageRepo

proc resolveCanonicalImageTag*(docker: DockerDriver, pgVersion: int): string {.inline.} =
  docker.resolveImageRepo(pgVersion) & ":" & $pgVersion

proc ensureImage*(docker: DockerDriver, pgVersion: int): bool =
  let repo = docker.resolveImageRepo(pgVersion)
  let imageTag = repo & ":" & $pgVersion
  if docker.isImagePresent(imageTag):
    return true
  let custom = getEnv("PGXCROWN_IMAGE", "").strip()
  if custom.len == 0 and repo == DefaultLocalImageRepo:
    let dockerDir = findPgxcrownDockerDir()
    if dockerDir.len > 0:
      return docker.buildPgxcrownImage(pgVersion, dockerDir)
  if docker.pullImage(imageTag):
    return true
  echo "ℹ️  Hint: pull '", DefaultRegistryImageRepo, ":", pgVersion,
       "' or build locally with: ./docker/build.sh ", pgVersion
  return false

proc removeContainer*(docker: DockerDriver, containerName: string): bool =
  let (_, exitCode) = docker.execCmdRaw("rm -f " & quoteShell(containerName))
  return exitCode == 0

proc startPgContainer*(docker: DockerDriver, containerName: string, pgVersion: int,
                       preloadSupervisor: bool = false): bool =
  discard docker.removeContainer(containerName)

  let imageTag = docker.resolveCanonicalImageTag(pgVersion)
  # Run container in background without mapping host ports to prevent any local database conflicts.
  # When shared_preload_libraries restarts are needed, keep PID 1 alive as a lightweight supervisor
  # so pg_ctl restart does not terminate the container.
  var runCmd = "run --name " & quoteShell(containerName) &
               " -e POSTGRES_PASSWORD=postgres" &
               " -e POSTGRES_HOST_AUTH_METHOD=trust -d"
  if preloadSupervisor:
    let superCmd = "docker-entrypoint.sh postgres >/tmp/pg_stdout.log 2>&1 & " &
                   "trap 'exit 0' TERM INT; while :; do sleep 1; done"
    runCmd.add " --entrypoint bash " & quoteShell(imageTag) & " -lc " & quoteShell(superCmd)
  else:
    runCmd.add " " & quoteShell(imageTag)

  let (output, exitCode) = docker.execCmdRaw(runCmd)
  if exitCode != 0:
    echo "❌ Failed to start Docker container '", containerName, "' with image '", imageTag, "': ", output
    return false
  return true

proc execInContainer*(docker: DockerDriver, containerName: string, cmd: string): (string, int) =
  let execCmd = "exec " & quoteShell(containerName) & " " & cmd
  return docker.execCmdRaw(execCmd)

proc copyIntoContainer*(docker: DockerDriver, containerName: string, srcPath: string, destPath: string): bool =
  let cpCmd = "cp " & quoteShell(srcPath) & " " & quoteShell(containerName & ":" & destPath)
  let (output, exitCode) = docker.execCmdRaw(cpCmd)
  if exitCode != 0:
    echo "❌ Failed to copy '", srcPath, "' to Docker container '", containerName, ":", destPath, "': ", output
    return false
  return true
