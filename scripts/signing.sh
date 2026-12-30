# 有 Developer ID 证书就用它签名，没有就用本机临时签名
SIGNING=()
IDENTITY=$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"$/\1/p' | head -1)
if [ -n "$IDENTITY" ]; then
  TEAM=${IDENTITY##*"("}; TEAM=${TEAM%")"}
  SIGNING=(CODE_SIGN_IDENTITY="$IDENTITY" DEVELOPMENT_TEAM="$TEAM")
fi
