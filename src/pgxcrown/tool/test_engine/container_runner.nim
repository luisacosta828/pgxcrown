import std/[os, strutils, times]
import oci_driver

type
  PgContainerContext* = object
    docker*: DockerDriver
    containerName*: string
    pgVersion*: int
    pkglibdir*: string
    extensiondir*: string

proc waitForPgReady*(docker: DockerDriver, containerName: string, timeoutSec: int = 35): bool =
  let startTime = epochTime()
  let readyCheckCmd =
    "bash -lc " & quoteShell(
      "pg_isready -h 127.0.0.1 -p 5432 -U postgres >/dev/null 2>&1 && " &
      "pg_isready -U postgres >/dev/null 2>&1 && " &
      "test \"$(psql -h 127.0.0.1 -U postgres -d postgres -Atc 'SELECT 1;' 2>/dev/null)\" = '1'"
    )
  while epochTime() - startTime < timeoutSec.float:
    let (_, exitCode) = docker.execInContainer(containerName, readyCheckCmd)
    if exitCode == 0:
      return true
    sleep(200)
  return false

proc inspectContainerPaths*(docker: DockerDriver, containerName: string): (string, string) =
  let (libOut, libCode) = docker.execInContainer(containerName, "pg_config --pkglibdir")
  let (shareOut, shareCode) = docker.execInContainer(containerName, "pg_config --sharedir")
  
  var pkglibdir = if libCode == 0 and libOut.strip.len > 0: libOut.strip else: "/usr/lib/postgresql/lib"
  var sharedir = if shareCode == 0 and shareOut.strip.len > 0: shareOut.strip else: "/usr/share/postgresql"
  var extensiondir = sharedir / "extension"

  return (pkglibdir, extensiondir)

proc setupPgSandbox*(docker: DockerDriver, containerName: string, pgVersion: int,
                     preloadSupervisor: bool = false): PgContainerContext =
  if not docker.ensureImage(pgVersion):
    quit("❌ Failed to ensure image for PostgreSQL " & $pgVersion)

  if not docker.startPgContainer(containerName, pgVersion, preloadSupervisor = preloadSupervisor):
    quit("❌ Failed to start container '" & containerName & "'")

  if not docker.waitForPgReady(containerName, timeoutSec = 35):
    let (logs, _) = docker.execCmdRaw("logs --tail 30 " & quoteShell(containerName))
    echo "❌ PostgreSQL did not become ready in container '", containerName, "'. Recent logs:\n", logs
    discard docker.removeContainer(containerName)
    quit("❌ Aborting test run due to container initialization timeout.")

  let (pkglibdir, extensiondir) = docker.inspectContainerPaths(containerName)
  # Ensure extension directory exists
  discard docker.execInContainer(containerName, "mkdir -p " & quoteShell(extensiondir))

  return PgContainerContext(
    docker: docker,
    containerName: containerName,
    pgVersion: pgVersion,
    pkglibdir: pkglibdir,
    extensiondir: extensiondir
  )

proc enableSharedPreloadAndRestart*(ctx: PgContainerContext, libraryName: string): bool =
  ## Configures `shared_preload_libraries` for `libraryName`, restarts PostgreSQL cleanly
  ## inside the supervised container, and verifies the server is ready with preload active.
  let (dataOut, dataCode) = ctx.docker.execInContainer(ctx.containerName, "psql -U postgres -Atc \"SHOW data_directory;\"")
  let dataDir = dataOut.strip()
  if dataCode != 0 or dataDir.len == 0:
    echo "❌ Failed to query PostgreSQL data_directory for shared_preload_libraries: ", dataOut
    return false

  let (binOut, binCode) = ctx.docker.execInContainer(ctx.containerName, "pg_config --bindir")
  let bindir = binOut.strip()
  if binCode != 0 or bindir.len == 0:
    echo "❌ Failed to query pg_config --bindir for shared_preload_libraries restart: ", binOut
    return false

  let escapedLib = libraryName.replace("'", "''")
  let alterSql = "ALTER SYSTEM SET shared_preload_libraries = '" & escapedLib & "';"
  let (alterOut, alterCode) = ctx.docker.execInContainer(ctx.containerName, "psql -U postgres -d postgres -c " & quoteShell(alterSql))
  if alterCode != 0:
    echo "❌ Failed to set shared_preload_libraries for '", libraryName, "': ", alterOut
    return false

  let innerPgCtl = quoteShell(bindir / "pg_ctl") & " -D " & quoteShell(dataDir) & " -l /tmp/pg_restarted.log -m fast -w restart"
  let restartShell =
    "if [ \"$(id -u)\" -eq 0 ]; then su - postgres -c " & quoteShell(innerPgCtl) & "; " &
    "else " & innerPgCtl & "; fi"
  let (restartOut, restartCode) = ctx.docker.execInContainer(ctx.containerName, "bash -lc " & quoteShell(restartShell))
  if restartCode != 0:
    let (pgLogOut, _) = ctx.docker.execInContainer(ctx.containerName, "bash -lc 'tail -n 40 /tmp/pg_restarted.log 2>/dev/null || tail -n 40 /tmp/pg_stdout.log 2>/dev/null || true'")
    echo "❌ PostgreSQL failed to restart with shared_preload_libraries = '", libraryName, "':\n", restartOut, "\n", pgLogOut
    return false

  if not ctx.docker.waitForPgReady(ctx.containerName, timeoutSec = 35):
    let (pgLogOut, _) = ctx.docker.execInContainer(ctx.containerName, "bash -lc 'tail -n 40 /tmp/pg_restarted.log 2>/dev/null || tail -n 40 /tmp/pg_stdout.log 2>/dev/null || true'")
    echo "❌ PostgreSQL did not become ready after shared_preload_libraries restart:\n", pgLogOut
    return false

  let (checkOut, checkCode) = ctx.docker.execInContainer(ctx.containerName, "psql -U postgres -Atc \"SHOW shared_preload_libraries;\"")
  if checkCode != 0 or libraryName notin checkOut:
    let (pgLogOut, _) = ctx.docker.execInContainer(ctx.containerName, "bash -lc 'tail -n 40 /tmp/pg_restarted.log 2>/dev/null || tail -n 40 /tmp/pg_stdout.log 2>/dev/null || true'")
    echo "❌ shared_preload_libraries verification failed (got '", checkOut.strip(), "', expected '", libraryName, "'):\n", pgLogOut
    return false
  return true

proc buildAndInstallProjectInContainer*(
  ctx: PgContainerContext,
  projectDir: string,
  projectName: string,
  isHook: bool = false,
  debug: bool = false,
  verbose: bool = false
): bool =
  ## Copies the project source into the pgxcrown container, compiles natively against the container's
  ## PostgreSQL headers, and installs the resulting extension into pkglibdir/extensiondir.
  let containerProjectDir = "/workspace/pgx/" & projectName
  let containerSrcDir = containerProjectDir / "src"

  let prepScript =
    "if [ ! -f /workspace/pgx/config.json ]; then pgxtool init >/dev/null; fi && " &
    "rm -rf " & quoteShell(containerProjectDir) & " && " &
    "mkdir -p " & quoteShell(containerProjectDir)
  let (prepOut, prepCode) = ctx.docker.execInContainer(
    ctx.containerName,
    "bash -lc " & quoteShell(prepScript)
  )
  if prepCode != 0:
    echo "❌ Failed to prepare container workspace for '", projectName, "':\n", prepOut
    return false

  let normalizedHostDir = projectDir.strip(leading = false, trailing = true, chars = {'/', '\\'})
  if not ctx.docker.copyIntoContainer(ctx.containerName, normalizedHostDir & "/.", containerProjectDir & "/"):
    return false

  let cleanArtifacts =
    "rm -rf " & quoteShell(containerProjectDir / ".pgx_build") & " " &
    quoteShell(containerSrcDir / projectName) & " " &
    quoteShell(containerSrcDir / (projectName & ".so")) & " " &
    quoteShell(containerSrcDir / ("lib" & projectName & ".so")) & " " &
    quoteShell(containerSrcDir / (projectName & ".control")) & " " &
    quoteShell(containerSrcDir / (projectName & ".sql")) & " " &
    quoteShell(containerSrcDir / "install.sh") & " " &
    quoteShell(containerSrcDir) & "/" & quoteShell(projectName) & "--*.sql " &
    quoteShell(containerSrcDir) & "/tmp_*"

  var buildCmd = "pgxtool build-extension " & quoteShell(projectName) & " --force"
  if debug: buildCmd.add " --debug"
  if verbose: buildCmd.add " --verbose"

  let installCmd =
    if isHook:
      "mkdir -p " & quoteShell(ctx.pkglibdir) & " && " &
      "if [ -f " & quoteShell(containerSrcDir / (projectName & ".so")) & " ]; then " &
      "cp -f " & quoteShell(containerSrcDir / (projectName & ".so")) & " " & quoteShell(ctx.pkglibdir / (projectName & ".so")) & "; " &
      "elif [ -f " & quoteShell(containerSrcDir / projectName) & " ]; then " &
      "cp -f " & quoteShell(containerSrcDir / projectName) & " " & quoteShell(ctx.pkglibdir / (projectName & ".so")) & "; fi"
    else:
      quoteShell(containerSrcDir / "install.sh")

  let buildScript =
    "set -e && " & cleanArtifacts & " && " & buildCmd & " && " & installCmd

  let (buildOut, buildCode) = ctx.docker.execInContainer(
    ctx.containerName,
    "bash -lc " & quoteShell(buildScript)
  )
  if buildCode != 0:
    echo "❌ Failed to compile/install '", projectName, "' inside PostgreSQL ", ctx.pgVersion, " container:\n", buildOut
    return false

  if verbose or debug:
    echo buildOut
  return true

proc injectExtensionFiles*(ctx: PgContainerContext, projectDir: string, projectName: string): bool =
  let srcDir = projectDir / "src"
  var soFile = srcDir / (projectName & ".so")
  if not fileExists(soFile):
    let plainFile = srcDir / projectName
    let libSo = srcDir / ("lib" & projectName & ".so")
    if fileExists(plainFile):
      soFile = plainFile
    elif fileExists(libSo):
      soFile = libSo

  if not fileExists(soFile):
    echo "❌ Binary shared library not found for extension '", projectName, "' in ", srcDir
    return false

  # Copy .so to pkglibdir / (projectName & ".so")
  let destSo = ctx.pkglibdir / (projectName & ".so")
  if not ctx.docker.copyIntoContainer(ctx.containerName, soFile, destSo):
    return false

  # Copy migrations SQL first (preserves upgrade scripts), then .control and generated .sql
  let migDir = projectDir / "migrations"
  if dirExists(migDir):
    for kind, path in walkDir(migDir):
      if kind == pcFile:
        let fn = extractFilename(path)
        if fn.endsWith(".sql"):
          let dest = ctx.extensiondir / fn
          if not ctx.docker.copyIntoContainer(ctx.containerName, path, dest):
            return false

  # Copy .control and .sql files to extensiondir
  for kind, path in walkDir(srcDir):
    if kind == pcFile:
      let fn = extractFilename(path)
      if fn.endsWith(".control") or fn.endsWith(".sql"):
        let dest = ctx.extensiondir / fn
        if not ctx.docker.copyIntoContainer(ctx.containerName, path, dest):
          return false

  return true

proc createCleanDatabase*(ctx: PgContainerContext, dbName: string, extensionName: string,
                          isHook: bool = false, preload: bool = false): bool =
  let quotedDbIdent = dbName.replace("\"", "\"\"")
  let quotedExtIdent = extensionName.replace("\"", "\"\"")

  # Drop old DB if exists
  discard ctx.docker.execInContainer(ctx.containerName, "psql -U postgres -d postgres -c " & quoteShell("DROP DATABASE IF EXISTS \"" & quotedDbIdent & "\" WITH (FORCE);"))
  
  # Create fresh DB
  let (createOut, createCode) = ctx.docker.execInContainer(ctx.containerName, "psql -U postgres -d postgres -c " & quoteShell("CREATE DATABASE \"" & quotedDbIdent & "\";"))
  if createCode != 0:
    echo "❌ Failed to create database '", dbName, "': ", createOut
    return false

  if isHook:
    if preload:
      let (chkOut, chkCode) = ctx.docker.execInContainer(ctx.containerName, "psql -U postgres -d " & quoteShell(dbName) & " -Atc \"SHOW shared_preload_libraries;\"")
      if chkCode != 0 or extensionName notin chkOut:
        echo "❌ Hook '", extensionName, "' was not active in shared_preload_libraries (got '", chkOut.strip(), "')"
        return false
    else:
      let escapedHook = extensionName.replace("'", "''")
      # Execute ALTER SYSTEM and pg_reload_conf in separate -c calls; psql wraps multi-statement -c in a transaction block.
      let alterSql = "ALTER SYSTEM SET session_preload_libraries = '" & escapedHook & "';"
      let (hookOut, hookCode) = ctx.docker.execInContainer(ctx.containerName, "psql -U postgres -d postgres -c " & quoteShell(alterSql))
      if hookCode != 0:
        echo "❌ Failed to configure session_preload_libraries for hook '", extensionName, "': ", hookOut
        return false
      let (reloadOut, reloadCode) = ctx.docker.execInContainer(ctx.containerName, "psql -U postgres -d postgres -c \"SELECT pg_reload_conf();\"")
      if reloadCode != 0:
        echo "❌ Failed to reload PostgreSQL configuration for hook '", extensionName, "': ", reloadOut
        return false
      let (verifyOut, verifyCode) = ctx.docker.execInContainer(ctx.containerName, "psql -U postgres -d " & quoteShell(dbName) & " -c " & quoteShell("LOAD '" & escapedHook & "';"))
      if verifyCode != 0:
        echo "❌ Failed to load hook shared library '", extensionName, "' in database '", dbName, "': ", verifyOut
        return false
  else:
    # Install extension in new DB
    let (extOut, extCode) = ctx.docker.execInContainer(ctx.containerName, "psql -U postgres -d " & quoteShell(dbName) & " -c " & quoteShell("CREATE EXTENSION \"" & quotedExtIdent & "\" CASCADE;"))
    if extCode != 0:
      echo "❌ Failed to run 'CREATE EXTENSION ", extensionName, "' in test database '", dbName, "': ", extOut
      let (logsOut, _) = ctx.docker.execCmdRaw("logs --tail 30 " & quoteShell(ctx.containerName))
      if logsOut.strip.len > 0:
        echo "Recent container logs:\n", logsOut
      return false

  return true

proc executeSqlInContainer*(ctx: PgContainerContext, dbName: string, localSqlPath: string): (string, int) =
  let containerSqlPath = "/tmp/current_test.sql"
  if not ctx.docker.copyIntoContainer(ctx.containerName, localSqlPath, containerSqlPath):
    return ("Failed to copy test script into container", 1)

  let innerPsql = "stdbuf -o0 -e0 psql -U postgres -d " & quoteShell(dbName) & " -X -a -P pager=off -v ON_ERROR_STOP=0 -f " & quoteShell(containerSqlPath) & " 2>&1"
  let psqlCmd = "bash -lc " & quoteShell(innerPsql)
  let (output, exitCode) = ctx.docker.execInContainer(ctx.containerName, psqlCmd)
  return (output, exitCode)

proc dropDatabase*(ctx: PgContainerContext, dbName: string): bool =
  let quotedDbIdent = dbName.replace("\"", "\"\"")
  let (_, code) = ctx.docker.execInContainer(ctx.containerName, "psql -U postgres -d postgres -c " & quoteShell("DROP DATABASE IF EXISTS \"" & quotedDbIdent & "\" WITH (FORCE);"))
  return code == 0

proc cleanupSandbox*(ctx: PgContainerContext) =
  discard ctx.docker.removeContainer(ctx.containerName)
