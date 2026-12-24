local _, ns = ...
if ns.DISABLED then return end
local DW = ns.DW
local RATE_LIMIT_WARNING = 543
local installedOn

function DW:SetupRateLimitWarningFilter()
  if not (self.db and self.db.hideRateLimitWarning == true) then return end
  local frame = UIErrorsFrame
  if not frame or frame == installedOn or type(frame.AddMessage) ~= "function" then return end

  -- Forever passes the game error ID as AddMessage's sixth argument.
  -- Leave the event handler, sounds, and DockWatch diagnostics in place.
  local addMessage = frame.AddMessage
  frame.AddMessage = function(receiver, ...)
    local id = select(6, ...)
    if DW.db and DW.db.hideRateLimitWarning == true and not DW.secret(id) and id == RATE_LIMIT_WARNING then
      return
    end
    return addMessage(receiver, ...)
  end
  installedOn = frame
end
