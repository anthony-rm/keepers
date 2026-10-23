-- Task 12b — batched deletion through Photos itself (Decision 2).
--
-- Usage: osascript delete_items.applescript <id> [<id> ...]
--
-- Prints ONE JSON line per id on stdout:
--     {"uuid":"...","outcome":"deleted"|"missed"|"error","message":"..."}
-- Photos' own `delete` moves items to Recently Deleted (30-day recovery);
-- nothing here touches the bundle on disk.
--
-- One bad id must not abort the batch: each id is handled independently and
-- reported independently.

on run argv
	if (count of argv) < 1 then return ""
	set output to ""
	repeat with i from 1 to (count of argv)
		set theID to item i of argv
		set outcome to "error"
		set message to ""
		try
			tell application "Photos"
				set hits to (every media item whose id is theID)
				if (count of hits) = 0 then
					set outcome to "missed"
					set message to "not found in the open library"
				else
					delete hits
					-- Photos is asynchronous: re-check rather than trust the call
					set remaining to (count of (every media item whose id is theID))
					if remaining = 0 then
						set outcome to "deleted"
						set message to "moved to Recently Deleted"
					else
						set outcome to "error"
						set message to "still present after delete"
					end if
				end if
			end tell
		on error errMsg number errNum
			set outcome to "error"
			set message to "osascript error " & errNum & ": " & errMsg
		end try
		set output to output & "{\"uuid\":\"" & theID & "\",\"outcome\":\"" & outcome & "\",\"message\":\"" & my escapeJSON(message) & "\"}" & linefeed
	end repeat
	return output
end run

on escapeJSON(theText)
	set cleaned to theText
	repeat with bad in {"\\", "\"", return, linefeed, tab}
		set cleaned to my replaceAll(cleaned, bad as text, " ")
	end repeat
	return cleaned
end escapeJSON

on replaceAll(theText, oldValue, newValue)
	set AppleScript's text item delimiters to oldValue
	set parts to text items of theText
	set AppleScript's text item delimiters to newValue
	set result to parts as text
	set AppleScript's text item delimiters to ""
	return result
end replaceAll