local OMap = {}
OMap.__index = OMap
OMap.__name = "hk_parser.Map"

function OMap.new()
  return setmetatable({ keys = {}, vals = {}, n = 0 }, OMap)
end

function OMap.is(x)
  return getmetatable(x) == OMap
end

-- value or nil (a stored `false` is a real value: compare with `== nil`)
function OMap:get(k)
  return self.vals[k]
end

function OMap:has(k)
  return self.vals[k] ~= nil
end

function OMap:set(k, v)
  if self.vals[k] == nil then
    self.n = self.n + 1
    self.keys[self.n] = k
  end
  self.vals[k] = v
end

function OMap:remove(k)
  local v = self.vals[k]
  if v == nil then return nil end
  local keys = self.keys
  for i = 1, self.n do
    if keys[i] == k then
      table.remove(keys, i)
      break
    end
  end
  self.n = self.n - 1
  self.vals[k] = nil
  return v
end

function OMap:len()
  return self.n
end

-- key at 1-based position i, or nil
function OMap:key_at(i)
  return self.keys[i]
end

return OMap
