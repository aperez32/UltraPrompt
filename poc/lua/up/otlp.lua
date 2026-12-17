-- OTLP/HTTP JSON decoding (logs and metrics) into plain Lua tables.

local M = {}

local function value(v)
  if type(v) ~= 'table' then return v end
  if v.stringValue ~= nil then return v.stringValue end
  if v.intValue ~= nil then return tonumber(v.intValue) end -- int64 arrives as a string
  if v.doubleValue ~= nil then return tonumber(v.doubleValue) end
  if v.boolValue ~= nil then return v.boolValue end
  if v.arrayValue then
    local out = {}
    for i, x in ipairs(v.arrayValue.values or {}) do out[i] = value(x) end
    return out
  end
  if v.kvlistValue then
    local out = {}
    for _, kv in ipairs(v.kvlistValue.values or {}) do out[kv.key] = value(kv.value) end
    return out
  end
  return nil
end

function M.attrs(list)
  local out = {}
  for _, kv in ipairs(list or {}) do out[kv.key] = value(kv.value) end
  return out
end

-- Numeric-looking strings to numbers (OTel event attributes are often strings).
local function numberish(t)
  for k, v in pairs(t) do
    if type(v) == 'string' and v:match('^%-?%d+%.?%d*$') then t[k] = tonumber(v) end
  end
  return t
end

-- -> list of { name = 'api_request', attrs = {...}, resource = {...}, time_ms }
function M.logs(doc)
  local out = {}
  for _, rl in ipairs(doc.resourceLogs or {}) do
    local res = M.attrs(rl.resource and rl.resource.attributes)
    for _, sl in ipairs(rl.scopeLogs or {}) do
      for _, rec in ipairs(sl.logRecords or {}) do
        local a = numberish(M.attrs(rec.attributes))
        local name = a['event.name'] or value(rec.body)
        if type(name) == 'string' then name = name:gsub('^claude_code%.', '') end
        out[#out + 1] = {
          name = name, attrs = a, resource = res,
          time_ms = tonumber(rec.timeUnixNano or rec.observedTimeUnixNano or 0) / 1e6,
        }
      end
    end
  end
  return out
end

-- Metric points, with cumulative series turned into deltas.
-- -> list of { name, value (delta), attrs, resource }
local last = {}
function M.metrics(doc)
  local out = {}
  for _, rm in ipairs(doc.resourceMetrics or {}) do
    local res = M.attrs(rm.resource and rm.resource.attributes)
    for _, sm in ipairs(rm.scopeMetrics or {}) do
      for _, metric in ipairs(sm.metrics or {}) do
        local data = metric.sum or metric.gauge or {}
        local cumulative = data.aggregationTemporality == 2 or data.aggregationTemporality == 'AGGREGATION_TEMPORALITY_CUMULATIVE'
        for _, dp in ipairs(data.dataPoints or {}) do
          local a = M.attrs(dp.attributes)
          local v = tonumber(dp.asDouble or dp.asInt or 0) or 0
          if cumulative and metric.sum then
            local keys = {}
            for k, x in pairs(a) do keys[#keys + 1] = k .. '=' .. tostring(x) end
            table.sort(keys)
            local key = metric.name .. '|' .. table.concat(keys, ',')
            local prev = last[key] or 0
            last[key] = v
            v = v - prev
          end
          if v ~= 0 or not metric.sum then
            out[#out + 1] = { name = metric.name, value = v, attrs = a, resource = res }
          end
        end
      end
    end
  end
  return out
end

return M
