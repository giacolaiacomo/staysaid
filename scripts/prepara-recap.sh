#!/bin/bash
# Fetches the engine of the meeting recap: llama.cpp's server, the release Staysaid was measured with.
# The archive is checked against a fixed hash; a copy already in terze/llama is used as it is.
set -euo pipefail
cd "$(dirname "$0")/.."
V=b13665
A=llama-$V-bin-macos-arm64.tar.gz
H=14bbc8c4fb70ce519b6c3b6483284b8b55bf2faafe376ef278155960573b4fb7
D=terze/llama
mkdir -p "$D"
if [ ! -f "$D/$A" ]; then
    # Under another name until it is whole: a download cut short must not pass for the archive at the next run.
    curl -sL --fail -o "$D/$A.part" "https://github.com/ggml-org/llama.cpp/releases/download/$V/$A"
    mv "$D/$A.part" "$D/$A"
fi
if [ "$(shasum -a 256 "$D/$A" | cut -c1-64)" != "$H" ]; then
    echo "prepara-recap: $A is not the file that was tested" >&2
    exit 1
fi
rm -rf "$D/motore" "$D/estratto"
mkdir -p "$D/motore" "$D/estratto"
tar xzf "$D/$A" -C "$D/estratto"
S="$D/estratto/llama-$V"
cp "$S/llama-server" "$D/motore/staysaid-recap"
cp "$S/libllama-server-impl.dylib" "$S/LICENSE" "$D/motore/"
# The versioned names are the ones the binaries ask for; the archive has them as links.
for L in libllama-common.1 libmtmd.1 libllama.1 libggml.1 libggml-cpu.1 libggml-blas.1 libggml-metal.1 libggml-rpc.1 libggml-base.1; do
    cp -L "$S/$L.dylib" "$D/motore/$L.dylib"
done
rm -rf "$D/estratto"
echo "prepara-recap: engine $V ready in $D/motore"
