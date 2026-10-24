-- Control test for the deletion bridge.
--
-- The sdef declares `delete` with a direct-parameter restricted to
-- `album | folder`.  This script shows the asymmetry directly: albums and
-- folders delete fine, media items do not.  Keep the `named` form -- `make`
-- takes a `named` parameter, not `with properties`.
on run
	set report to ""
	tell application "Photos"
		try
			set newAlbum to make new album named "ZZ Keepers Delete Test"
		on error errMsg number errNum
			return "album create FAILED: " & errNum & " " & errMsg
		end try

		try
			delete newAlbum
			set report to report & "album delete:    OK" & linefeed
		on error errMsg number errNum
			set report to report & "album delete:    FAILED " & errNum & " " & errMsg & linefeed
		end try

		try
			set newFolder to make new folder named "ZZ Keepers Folder Test"
			delete newFolder
			set report to report & "folder delete:   OK" & linefeed
		on error errMsg number errNum
			set report to report & "folder delete:   FAILED " & errNum & " " & errMsg & linefeed
		end try

		try
			set probe to first media item whose filename contains "KEEPERS_PROBE"
			delete probe
			set report to report & "media item:      OK (unexpected!)" & linefeed
		on error errMsg number errNum
			set report to report & "media item:      FAILED " & errNum & " " & errMsg & linefeed
		end try
	end tell
	return report
end run
