set -e
cd "$(dirname "$0")"
DEVECO_STUDIO_HOME="${DEVECO_STUDIO_HOME:-/Applications/DevEco-Studio.app/Contents}"
export PATH="$DEVECO_STUDIO_HOME/tools/node/bin:$DEVECO_STUDIO_HOME/tools/hvigor/bin:$PATH"
export DEVECO_SDK_HOME="$DEVECO_STUDIO_HOME/sdk"
export DEVECO_SDK_ROOT="$DEVECO_SDK_HOME"
hvigorw --mode module -p module=entry@default -p product=default -p buildMode=debug assembleHap --no-daemon
