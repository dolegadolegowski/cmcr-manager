import Foundation

/// Who has an application open, for everything that replaces applications on the iMacs: the updates through Homebrew
/// (Scripts+CaskUpdates.swift) and the installers (`Scripts.installLibrary`). Read-only; needs `cmcr_ps` and
/// `cmcr_realdir` of `RemoteScript.library`.
public extension Scripts {
    static let openAppsLibrary = #"""
    # cmcr_open_bundles DIR – „pid uid user<TAB>Name.app” of every process a person (uid ≥ 501) runs from an application
    # in DIR: in the session at the screen, in background sessions, and helpers inside the bundle (the Gradle daemons on
    # Android Studio's Java). An application in a subfolder keeps it („Utilities/X.app”). A copy Gatekeeper runs
    # translocated (…/AppTranslocation/<uuid>/d/Name.app) counts by its name: where it was started from is not known.
    cmcr_open_bundles() {
      local real; real="$(cmcr_realdir "$1")"
      cmcr_ps -axww -o pid=,uid=,user=,comm= 2>/dev/null | A="$1/" B="${real:-$1}/" awk '
        $2 >= 501 {
          c = $0; sub(/^ *[0-9]+ +[0-9]+ +[^ ]+ +/, "", c)
          if (index(c, "/System/Volumes/Data/") == 1) c = substr(c, 21)
          n = ""
          if (index(c, ENVIRON["A"]) == 1) n = substr(c, length(ENVIRON["A"]) + 1)
          else if (index(c, ENVIRON["B"]) == 1) n = substr(c, length(ENVIRON["B"]) + 1)
          else if ((i = index(c, "/AppTranslocation/")) > 0) {
            r = substr(c, i); if ((j = index(r, "/d/")) > 0) n = substr(r, j + 3)
          }
          if ((e = index(n, ".app/")) > 0) print $1, $2, $3 "\t" substr(n, 1, e + 3)
        }'
    }
    # cmcr_open_procs DIR NAMES – „pid uid user” of the processes of the applications NAMES (one per line) in DIR.
    cmcr_open_procs() {
      cmcr_open_bundles "$1" | N="$2" awk -F'\t' '
        BEGIN { n = split(ENVIRON["N"], a, "\n"); for (i = 1; i <= n; i++) if (a[i] != "") want[tolower(a[i])] = 1 }
        tolower($2) in want { print $1 }'
    }
    # cmcr_users_of – „jan, ola” from „pid uid user” lines on stdin (an account name that is not letters, digits and
    # ._- is shown as „?”).
    cmcr_users_of() {
      awk '{ u = $3; if (u !~ /^[A-Za-z0-9._-]+$/) u = "?"; if (!(u in s)) { s[u] = 1; l = l (l == "" ? "" : ", ") u } } END { print l }'
    }
    """#
}
