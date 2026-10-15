|ARROWDBG#!/bin/bash
|ARROWDBG# usage: tools/ui_shots/shoot.sh <WxH> <outdir> [only=a,b]
|ARROWDBG# Renders from a COPY of the project with an isolated user:// so the driver can never touch the real save.
|ARROWDBGcd "$(dirname "$0")/../.."
|ARROWDBGSRC="$(pwd -W)"; DST="$(cygpath -w "${TEMP:-/tmp}")\bs_shots"
|ARROWDBGMSYS2_ARG_CONV_EXCL="*" robocopy "$SRC" "$DST" /MIR /XD android builds .git .claude /NFL /NDL /NJH /NJS /NP > /dev/null
|ARROWDBGsed -i 's|^config/name="BeamShift"$|config/name="BeamShift"\nconfig/use_custom_user_dir=true\nconfig/custom_user_dir_name="BeamShiftShotsTmp"|' "$(cygpath -u "$DST")/project.godot"
|ARROWDBGrm -rf "$APPDATA/BeamShiftShotsTmp"
|ARROWDBG/d/Godot_v4.7.1-stable_win64.exe --path "$DST" --resolution "$1" res://tools/ui_shots/ui_shots.tscn -- out="$2" $3 2>&1 | grep -i "error|ENERGY|MGLOW\|MGLOW\|PEAK\|ARROWDBG" | grep -v "BUG: Unref\|leaked\|PagedAlloc" | head -30
