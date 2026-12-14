"""Build an sdist that is downloaded by Bazel from a direct reference."""

load("@pypackaging.bzl", "pypackaging")
load(":pep508_requirement.bzl", "split_options", "to_pep508")

# One single-character string per byte value.
_BYTES = (
    "\000\001\002\003\004\005\006\007\010\011\012\013\014\015\016\017" +
    "\020\021\022\023\024\025\026\027\030\031\032\033\034\035\036\037" +
    "\040\041\042\043\044\045\046\047\050\051\052\053\054\055\056\057" +
    "\060\061\062\063\064\065\066\067\070\071\072\073\074\075\076\077" +
    "\100\101\102\103\104\105\106\107\110\111\112\113\114\115\116\117" +
    "\120\121\122\123\124\125\126\127\130\131\132\133\134\135\136\137" +
    "\140\141\142\143\144\145\146\147\150\151\152\153\154\155\156\157" +
    "\160\161\162\163\164\165\166\167\170\171\172\173\174\175\176\177" +
    "\200\201\202\203\204\205\206\207\210\211\212\213\214\215\216\217" +
    "\220\221\222\223\224\225\226\227\230\231\232\233\234\235\236\237" +
    "\240\241\242\243\244\245\246\247\250\251\252\253\254\255\256\257" +
    "\260\261\262\263\264\265\266\267\270\271\272\273\274\275\276\277" +
    "\300\301\302\303\304\305\306\307\310\311\312\313\314\315\316\317" +
    "\320\321\322\323\324\325\326\327\330\331\332\333\334\335\336\337" +
    "\340\341\342\343\344\345\346\347\350\351\352\353\354\355\356\357" +
    "\360\361\362\363\364\365\366\367\370\371\372\373\374\375\376\377"
)

_HEX = "0123456789ABCDEF"

# The characters that are not escaped in the path of the URL: the RFC 3986
# unreserved characters and the path separator.
_SAFE = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/"

_ESCAPES = {
    _BYTES[i]: "%" + _HEX[i // 16] + _HEX[i % 16]
    for i in range(256)
    if _BYTES[i] not in _SAFE
}

def local_sdist_requirement(requirement, path):
    """Point a direct reference requirement to the downloaded sdist.

    `pip` fetches the URL of a `name @ <url>` requirement itself and ignores
    `--find-links`, so the file that Bazel has downloaded would not be used:
    the archive would be downloaded twice and without the Bazel downloader
    configuration, e.g. the credential helpers.

    Args:
        requirement: {type}`str` the requirement line, e.g.
            `foo[extra] @ https://example.org/foo.tar.gz#subdirectory=dir`
            with options such as `--hash=sha256:deadbeef`.
        path: {type}`str` the absolute path of the downloaded sdist.

    Returns:
        {type}`str` the requirement line with the URL replaced by the
        `file://` URL of the sdist, where the extras, the fragment (e.g. the
        `subdirectory`), the marker and the options (e.g. the hashes) are
        kept. The requirement is returned as is if it is not a direct
        reference, e.g. `foo==1.0`.
    """
    spec, options = split_options(requirement)
    head, at, _ = spec.partition("@")
    if not at or "=" in head:
        # Not a direct reference, or the legacy `name==version @ url` form
        # accepted by `rules_python` rather than PEP 508.
        return requirement

    req = pypackaging.requirements.parse(to_pep508(spec))
    if not req.url:
        return requirement

    _, has_fragment, fragment = req.url.partition("#")

    parts = [req.raw_name]
    if req.raw_extras:
        parts.append("[{}]".format(",".join(req.raw_extras)))
    parts.append(" @ file://" + _file_url_path(path))
    if has_fragment:
        parts.append("#" + fragment)
    if req.marker_str:
        parts.append(" ; " + req.marker_str)
    if options.strip():
        parts.append(" " + options.strip())
    return "".join(parts)

def _file_url_path(path):
    """Percent-encode an absolute path for a `file://` URL.

    A `\\` is a separator only in a Windows path, e.g. `C:\\foo` or
    `\\\\server\\share`; in a POSIX path it is a literal character and is
    percent-encoded.

    Args:
        path: {type}`str` the absolute filesystem path.

    Returns:
        {type}`str` the percent-encoded path portion of a `file://` URL.
    """
    drive = ""
    if len(path) > 1 and path[1] == ":" and path[0].isalpha():
        # e.g. `C:\foo` on Windows
        path = path.replace("\\", "/")
        drive, path = "/" + path[:2], path[2:]
    elif path.startswith("\\\\"):
        # A UNC path, e.g. `\\server\share` on Windows
        path = path.replace("\\", "/")

    return drive + "".join([_ESCAPES.get(c, c) for c in path.elems()])
