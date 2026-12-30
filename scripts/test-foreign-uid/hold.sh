# test-foreign-uid hold nobody UUID SECONDS runs this as nobody: /usr/bin/bash hold.sh lw-other --resume=UUID SECONDS.
# Its command line carries the tag, so release (pkill -f) and the tests can find it; it sleeps, then ends.
/usr/bin/sleep "$3"
:
