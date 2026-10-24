-- Task 2 probe: can Photos' AppleScript bridge delete a media item (-> Recently Deleted)?
--
-- Usage:
--   osascript scripts/probe_delete.applescript list 10
--        -> prints the 10 most recent media items (id + filename) so a
--           sacrificial item can be chosen by hand.
--   osascript scripts/probe_delete.applescript delete <id>
--        -> deletes exactly one media item, then re-checks its presence and
--           reports whether it survived (i.e. was trashed) or was truly gone.
--   osascript scripts/probe_delete.applescript find <id>
--        -> reports whether the item is still in the library.
--
-- There is deliberately no "delete everything in a range" mode: a probe must
-- not be able to mass-delete by accident.

on run argv
	if (count of argv) < 1 then
		set cmd to "help"
	else
		set cmd to item 1 of argv
	end if

	if cmd is "list" then
		set n to 10
		if (count of argv) >= 2 then set n to (item 2 of argv) as integer
		tell application "Photos"
			set allItems to (every media item whose date is not missing value)
			set out to ""
			set total to count of allItems
			set lim to n
			if total < lim then set lim to total
			repeat with i from 1 to lim
				set mi to item i of allItems
				try
					set out to out & (id of mi) & tab & (filename of mi) & tab & (date of mi as string) & linefeed
				on error errMsg
					set out to out & (id of mi) & tab & "<err: " & errMsg & ">" & linefeed
				end try
			end repeat
			return out
		end tell
	else if cmd is "find" then
		set targetID to item 2 of argv
		tell application "Photos"
			set hits to (every media item whose id is targetID)
			return "present: " & (count of hits)
		end tell
	else if cmd is "delete" then
		set targetID to item 2 of argv
		tell application "Photos"
			set hits to (every media item whose id is targetID)
			if (count of hits) = 0 then return "NOT FOUND: " & targetID
			set mi to item 1 of hits
			set fname to filename of mi
		end tell
		-- The deletion itself: the whole point of the probe.
		tell application "Photos"
			delete (every media item whose id is targetID)
		end tell
		delay 1
		tell application "Photos"
			set stillThere to count of (every media item whose id is targetID)
		end tell
		return "deleted id=" & targetID & " file=" & fname & " still_present=" & stillThere
	else
		return "usage: list [n] | find <id> | delete <id>"
	end if
end run