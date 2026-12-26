# s6 with s6-ftrigrd fixed, and the s6 tools built against it: libs6 runs s6-ftrigrd from the s6
# it was built with, so s6-rc and s6-linux-init need rebuilding too.
{
  s6,
  s6-rc,
  s6-linux-init,
}:
let
  s6' = s6.overrideAttrs (o: {
    patches = o.patches or [ ] ++ [ ./s6-ftrigrd-stale-entries.patch ];
  });
in
{
  s6 = s6';
  s6-rc = s6-rc.override { s6 = s6'; };
  s6-linux-init = s6-linux-init.override { s6 = s6'; };
}
