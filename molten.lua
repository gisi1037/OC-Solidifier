-- molten.lua  |  GTNH 2.9.1 / OpenOS / GTNH OpenComputers 1.12.71
-- Connect an Adapter to an ME Interface. Keep the interface idle and isolated.
-- molten preview   |   molten apply   |   molten undo <backup>
-- Use only on EBF patterns. Inputs stay unchanged.
local component=require("component")
local ser=require("serialization")
local fs=require("filesystem")
local shell=require("shell")
local args={...}
local cmd=args[1] or "preview"
local function usage()
  print("molten preview|apply [addr=prefix] [side=0..5] [slot=N]")
  print("molten apply --skip-errors   Convert resolved slots and report skips")
  print("molten undo <backup> [slot=N]    molten list")
  print("Use an idle ME Interface. Use only EBF patterns.")
end
if cmd=="help" or cmd=="-h" or cmd=="--help" then usage() return end
local opt={}
for i=(cmd=="undo" and 3 or 2),#args do
  local k,v=args[i]:match("^(%a+)=(.+)$")
  if args[i]=="--skip-errors" and cmd=="apply" then opt.skip=true
  elseif k=="slot" or k=="side" then
    assert(v:match("^%d+$"),"Use a numeric "..k)
    opt[k]=tonumber(v)
  elseif k=="addr" then opt.addr=v
  else usage() return end
end
assert(not opt.side or opt.side<=5,"Invalid side")
assert(not opt.slot or opt.slot>0,"Slots start at 1")
local function loadBackup(path)
  local f=assert(io.open(path,"rb"))
  local raw=f:read("*a"); f:close()
  local b=assert(ser.unserialize(raw))
  assert(b.format=="molten291v1" and b.rows and b.addr,"Invalid backup")
  return b
end
local saved
if cmd=="undo" then
  assert(args[2],"Specify a backup file")
  saved=loadBackup(shell.resolve(args[2]))
  opt.addr,opt.side=saved.addr,saved.side
elseif cmd~="apply" and cmd~="preview" and cmd~="list" then usage() return end
-- Adapters expose the adjacent driver's component. Its name is not fixed.
-- In component.methods, false means synchronized, not missing.
local function discover()
  local found,seen={},0
  local required={"getInterfacePattern","setInterfacePatternOutput","clearInterfacePatternOutput"}
  local function probe(addr,...)
    local ok,value,reason=pcall(component.invoke,addr,"getInterfacePattern",...)
    if not ok then return false,tostring(value) end
    if value==nil and reason then return false,tostring(reason) end
    return true -- nil without an error is an empty slot
  end
  local function add(addr,kind,side)
    found[#found+1]={addr=addr,side=side}
    print(kind.." addr="..addr..(side and " side="..side or ""))
  end
  for addr,kind in component.list() do
    if not opt.addr or addr:sub(1,#opt.addr)==opt.addr then
      seen=seen+1
      local ok,methods,why=pcall(component.methods,addr)
      if not ok or not methods then
        print(kind.." "..addr..": "..tostring(why or methods))
      else
        local missing={}
        for _,method in ipairs(required) do
          if methods[method]==nil then missing[#missing+1]=method end
        end
        if #missing==0 then
          -- The GTNH block driver allows an omitted slot and defaults to 1.
          -- The part driver requires a side. Never guess by sending a side
          -- to a block, which would shift every write argument by one.
          local block,reason=probe(addr)
          if block then
            if opt.side==nil then add(addr,kind)
            elseif cmd=="list" or opt.addr then print(addr.." is a block. Omit side=.") end
          elseif not saved or saved.side~=nil then
            local before=#found
            for side=opt.side or 0,opt.side or 5 do
              local valid,err=probe(addr,side,1)
              if valid then add(addr,kind,side)
              elseif cmd=="list" and not err:find("no matching part",1,true) then
                print(addr.." side="..side..": "..err)
              end
            end
            if before==#found then print(addr.." no readable interface: "..reason) end
          else print(addr.." backup target unavailable: "..reason) end
        elseif cmd=="list" and (opt.addr or kind:find("adapter") or kind:find("interface")
            or methods.getInterfacePattern~=nil) then
          print(kind.." "..addr.." lacks "..table.concat(missing,", "))
        end
      end
    end
  end
  if cmd=="list" or #found==0 then
    print("Checked "..seen.." components, found "..#found.." compatible interfaces.")
    if #found==0 then
      print("Connect the Adapter to this OC network and an ME Interface.")
      print("Check the Adapter face touching the interface. Run molten list.")
    end
  end
  return found
end
local candidates=discover()
if cmd=="list" or #candidates==0 then return end
if #candidates>1 then
  print("Multiple interfaces. Select addr=prefix and, if needed, side=N. No edits.")
  return
end
local address=candidates[1].addr
opt.side=candidates[1].side
local function api(method,...)
  if opt.side then return component.invoke(address,method,opt.side,...) end
  return component.invoke(address,method,...)
end
local function hex(s)
  if not s or #s==0 then return "-" end
  return (s:gsub(".",function(c) return string.format("%02x",c:byte()) end))
end
local function bytes(s)
  if not s or s=="-" then return nil end
  return (s:gsub("..",function(c) return string.char(tonumber(c,16)) end))
end
local function int(n)
  assert(type(n)=="number" and n>0 and n<=9007199254740991 and n%1==0,
         "Count outside exact Lua range")
  return string.format("%.0f",n)
end
local function norm(list)
  assert(type(list)=="table","Pattern details missing")
  local t={}
  for i,x in pairs(list) do
    if type(i)=="number" and x then
      assert(i>=1 and i<=512 and x.name,"Invalid stack or slot")
      local fluid=x.amount~=nil or x.type=="fluid"
      assert(not x.hasTag or (not fluid and type(x.tag)=="string"),"Cannot preserve hidden NBT")
      assert(fluid or x.damage~=nil,"Missing item damage")
      t[i]={name=x.name,d=not fluid and x.damage or nil,q=int(x.size or x.amount),tag=hex(x.tag)}
    end
  end
  return t
end
local function read(slot)
  local p,reason=api("getInterfacePattern",slot)
  if not p then assert(not reason,reason);return nil end
  assert(p.isCraftable==false,"Not an AE2 processing pattern")
  return {ins=norm(p.inputs),outs=norm(p.outputs),label=next(p.outputs) and
    (p.outputs[next(p.outputs)].label or p.outputs[next(p.outputs)].name) or "?"}
end
local function eq(a,b)
  for i,x in pairs(a) do
    local y=b[i]
    if not y or x.name~=y.name or x.d~=y.d or x.q~=y.q or x.tag~=y.tag then return false end
  end
  for i in pairs(b) do if not a[i] then return false end end
  return true
end
local function replace(slot,target)
  local current=assert(read(slot),"Pattern gone").outs
  assert(#target>0,"Empty target")
  for i,x in ipairs(target) do
    if not eq({x},{current[i]}) then
      local size=tonumber(x.q)
      local detail={name=x.name,damage=x.d,size=size,tag=bytes(x.tag)}
      if not x.d then detail.amount=math.min(size,2147483647) end
      assert(api("setInterfacePatternOutput",slot,i,detail,x.d and "item" or "fluid"))
    end
  end
  for i=#current,#target+1,-1 do
    assert(api("clearInterfacePatternOutput",slot,i))
  end
end
local function checked(slot,ins,expected)
  local p=assert(read(slot),"Pattern gone")
  assert(eq(p.ins,ins),"Input changed in slot "..slot)
  assert(eq(p.outs,expected),"Output mismatch in slot "..slot)
end
local function describe(outputs)
  local parts={}
  for _,x in ipairs(outputs) do
    parts[#parts+1]=x.q..(x.d and "x " or "L ")..x.name..(x.d and ":"..x.d or "")
  end
  return table.concat(parts," + ")
end
local skipped={}
local function skip(slot,reason)
  skipped[#skipped+1]=slot
  print("Skipped slot "..slot..": "..tostring(reason))
end
local function summary()
  if #skipped>0 then
    table.sort(skipped)
    print("Skipped "..#skipped.." slot(s): "..table.concat(skipped,", "))
  end
end
local function run(rows,undo)
  local pending={}
  for _,r in ipairs(rows) do
    if not opt.slot or r.slot==opt.slot then
      local before,after=r.old,r.new
      if undo then before,after=after,before end
      local p=assert(read(r.slot),"Missing slot "..r.slot)
      assert(eq(p.ins,r.ins),"Input changed in slot "..r.slot)
      if not eq(p.outs,after) then
        -- Also accept a partially completed write during recovery.
        if undo and not eq(p.outs,before) then
          for i,x in pairs(p.outs) do
            assert(eq({x},{r.old[i]}) or eq({x},{r.new[i]}),"Unrelated edit in slot "..r.slot)
          end
        else assert(eq(p.outs,before),"Outputs changed in slot "..r.slot) end
        pending[#pending+1]={slot=r.slot,ins=r.ins,src=p.outs,dst=after}
      end
    end
  end
  local changed=0
  for i,r in ipairs(pending) do
    checked(r.slot,r.ins,r.src)
    local ok,err=pcall(function()
      replace(r.slot,r.dst);checked(r.slot,r.ins,r.dst)
    end)
    if not ok then
      print("Failed slot "..r.slot..": "..tostring(err))
      for j=i,(opt.skip and i or 1),-1 do
        local a=pending[j]
        local done,msg=pcall(function()
          local p=assert(read(a.slot))
          assert(eq(p.ins,a.ins),"Input changed")
          if not eq(p.outs,a.src) then replace(a.slot,a.src) end
          checked(a.slot,a.ins,a.src)
        end)
        if not done then
          print("CHECK SLOT "..a.slot.." manually: "..tostring(msg))
          if opt.skip then error("Could not verify rollback. Stopped. Check the backup.") end
        end
      end
      if not opt.skip then error("Stopped. Check rollback messages and backup.") end
      skip(r.slot,"write failed, original verified")
    else
      changed=changed+1
      print((undo and "Restored " or "Verified ")..r.slot)
    end
  end
  print(changed.." slot(s) changed.")
  summary()
end
if saved then run(saved.rows,true) return end
-- GTNH 2.9.1 Godforge.initMoltenModuleRecipes. Each row stores
-- input ID:count pairs | output ID:count pairs. Zero means a tool.
local names=[==[
gregtech:gt.integrated_circuit@2
gregtech:gt.metaitem.01@2515
gregtech:gt.metaitem.03@32761
gregtech:gt.metaitem.03@4147
molten.mellion
phononcrystalsolution
bartworks:gt.bwMetaGenerateddust@10112
gregtech:gt.metaitem.01@2141
phononmedium
TwilightForest:tile.TFSapling@0
sulfuricacid
poisonousslurry
gregtech:gt.integrated_circuit@1
gregtech:gt.metaitem.01@2201
Botania:manaResource@0
molten.manasteel
minecraft:blaze_powder@0
minecraft:obsidian@0
molten.draconium
DraconicEvolution:infusedObsidian@0
gregtech:gt.metaitem.01@2516
gregtech:gt.metaitem.01@2611
EnderIO:blockFusedQuartz@0
gregtech:gt.metaitem.01@2523
gregtech:gt.metaitem.01@2890
gregtech:gt.metaitem.01@2522
gregtech:gt.integrated_circuit@11
gregtech:gt.metaitem.01@2364
oxygen
EnderIO:itemAlloy@6
molten.darksteel
gregtech:gt.metaitem.01@2503
gregtech:gt.metaitem.01@2535
liquidnitrogen
GoodGenerator:aluminumNitride@0
carbonmonoxide
gregtech:gt.metaitem.01@2504
gregtech:gt.metaitem.01@2697
hydrogen
miscutils:itemCellStableMoltenSaltBase@0
miscutils:itemCellUraniumHexafluoride@0
IC2:itemCellEmpty@15
molten.lftrfuelbase
dreamcraft:BioOrganicMesh@0
IC2:itemPartCarbonMesh@0
dreamcraft:BioCarbonPlate@0
IC2:itemPartCarbonPlate@0
dreamcraft:BioChunk@0
IC2:itemPartCoalChunk@0
Railcraft:firestone.cracked@0
lava
minecraft:redstone_block@0
Railcraft:firestone.refined@5000
Railcraft:firestone.cut@0
RandomThings:ingredient@3
gregtech:gt.metaitem.01@2032
RandomThings:ingredient@4
dreamcraft:StargateCrystalDust@0
molten.magnetohydrodynamicallyconstrainedstarmatter
SGCraft:sgControllerCrystal@0
sgcrystalslurry
SGCraft:sgCoreCrystal@0
StevesCarts:ModuleComponents@11
StevesCarts:ModuleComponents@12
minecraft:glass@0
TConstruct:GlassBlock@0
minecraft:glass_pane@0
TConstruct:GlassPane@0
gregtech:gt.metaitem.01@2346
TwilightForest:item.fieryIngot@0
molten.fierysteel
appliedenergistics2:tile.BlockQuartzGlass@0
bartworks:gt.bwMetaGenerateddustSmall@18
bartworks:gt.bwMetaGenerateddustSmall@6
molten.glass
bartworks:BW_ExtraGlass@0
bartworks:BW_TieredGlass@6
hydrofluoricacid_gt5u
bartworks:BW_ExtraGlass@1
bartworks:BW_TieredGlass@7
bartworks:BW_ExtraGlass@2
bartworks:BW_TieredGlass@8
bartworks:BW_ExtraGlass@3
bartworks:BW_TieredGlass@9
bartworks:BW_ExtraGlass@4
bartworks:BW_TieredGlass@10
bartworks:BW_ExtraGlass@5
gregtech:gt.integrated_circuit@24
gregtech:gt.metaitem.01@2029
bartworks:gt.bwMetaGenerateddust@10014
fluoroantimonic acid
gregtech:gt.integrated_circuit@16
gregtech:gt.metaitem.01@2327
acid naquadah emulsion
bartworks:gt.bwMetaGenerateddust@10024
molten.extremely unstable naquadah
gregtech:gt.metaitem.01@2326
bartworks:gt.bwMetaGenerateddust@10035
bartworks:gt.bwMetaGenerateddust@10054
bartworks:gt.bwMetaGenerateddust@10055
low quality naquadah emulsion
miscutils:item.BasicAgrichemItem@2
bartworks:gt.bwMetaGenerateddust@10098
molten.lithium chloride
gregtech:gt.metaitem.01@2018
hafnium tetrachloride solution
bartworks:gt.bwMetaGenerateddust@11001
gregtech:gt.metaitem.01@2377
bartworks:gt.bwMetaGenerateddust@11023
bartworks:gt.bwMetaGenerateddust@11024
bartworks:gt.bwMetaGenerateddust@11027
gregtech:gt.metaitem.01@2010
bartworks:gt.bwMetaGenerateddust@11028
bartworks:gt.bwMetaGenerateddust@11031
chlorine
bartworks:gt.bwMetaGenerateddust@11032
bartworks:gt.bwMetaGenerateddust@11037
bartworks:gt.bwMetaGenerateddust@11038
bartworks:gt.bwMetaGenerateddust@11314
gregtech:gt.metaitem.01@2243
gregtech:gt.metaitem.01@2943
bartworks:gt.bwMetaGenerateddust@11043
gregtech:gt.metaitem.01@2944
water
filtered bastnasite mud
bartworks:gt.bwMetaGenerateddust@11107
bartworks:gt.bwMetaGenerateddust@11108
bartworks:gt.bwMetaGenerateddust@11110
fluorine
gregtech:gt.metaitem.01@2096
bartworks:gt.bwMetaGenerateddust@18
bartworks:gt.bwMetaGenerateddust@29900
bartworks:gt.bwMetaGenerateddust@29901
argon
bartworks:gt.bwMetaGeneratedingot@10053
bartworks:gt.bwMetaGenerateddust@30
molten.zinc
helium
krypton
neon
nitrogen
oganesson
radon
xenon
bartworks:gt.bwMetaGenerateddust@46
bartworks:gt.bwMetaGenerateddust@47
bartworks:gt.bwMetaGenerateddust@49
molten.potassium disulfate
bartworks:gt.bwMetaGenerateddust@60
rhodium sulfate
gregtech:gt.metaitem.01@2836
saltwater
bartworks:gt.bwMetaGenerateddust@65
bartworks:gt.bwMetaGenerateddust@69
steam
hydrochloricacid_gt5u
acidic osmium solution
bartworks:gt.bwMetaGenerateddust@70
bartworks:gt.bwMetaGenerateddust@71
bartworks:gt.bwMetaGenerateddust@73
bartworks:gt.bwMetaGenerateddust@79
gregtech:gt.metaitem.01@2817
bartworks:gt.bwMetaGenerateddust@80
gregtech:gt.metaitem.01@2509
bartworks:gt.bwMetaGeneratedgemFlawed@35
bartworks:gt.bwMetaGenerateddust@3
bartworks:gt.bwMetaGenerateddust@6
bartworks:gt.bwMetaGeneratedgemFlawed@4
bartworks:gt.bwMetaGenerateddust@10052
gregtech:gt.metaitem.01@2026
thorium-232 tetrafluoride
bartworks:gt.bwMetaGenerateddust@91
calcium chloride
molten.zn-th alloy
bartworks:gt.bwMetaGenerateddust@11350
gregtech:gt.metaitem.01@2030
gregtech:gt.metaitem.01@2035
bartworks:gt.bwMetaGeneratedingot@11351
bartworks:gt.bwMetaGenerateddust@11351
bartworks:gt.bwMetaGeneratedingot@30
bartworks:gt.bwMetaGenerateddust@39
bartworks:gt.bwMetaGeneratedingot@39
molten.californium
bartworks:gt.bwMetaGeneratedingot@40
molten.calcium
bartworks:gt.bwMetaGenerateddust@10022
bartworks:gt.bwMetaGeneratedingotHot@10022
molten.atomic separation catalyst
GoodGenerator:rawAtomicSeparationCatalyst@0
bartworks:gt.bwMetaGeneratedplate@10023
molten.plutonium
bartworks:gt.bwMetaGeneratedingotHot@10024
bartworks:gt.bwMetaGenerateddust@10082
bartworks:gt.bwMetaGeneratedingotHot@10082
molten.zircaloy-4
bartworks:gt.bwMetaGenerateddust@10083
bartworks:gt.bwMetaGeneratedingotHot@10083
molten.zircaloy-2
bartworks:gt.bwMetaGenerateddust@10084
bartworks:gt.bwMetaGeneratedingotHot@10084
molten.incoloy-903
bartworks:gt.bwMetaGenerateddust@10085
bartworks:gt.bwMetaGeneratedingotHot@10085
molten.adamantium alloy
bartworks:gt.bwMetaGenerateddust@10096
bartworks:gt.bwMetaGeneratedingotHot@10096
molten.mar-m200 steel
bartworks:gt.bwMetaGeneratedingot@10096
gregtech:gt.metaitem.01@11065
bartworks:gt.bwMetaGeneratedingotHot@10097
molten.mar-ce-m200 steel
bartworks:gt.bwMetaGenerateddust@10097
bartworks:gt.bwMetaGenerateddust@10099
bartworks:gt.bwMetaGeneratedingotHot@10099
molten.signalium
bartworks:gt.bwMetaGenerateddust@10101
bartworks:gt.bwMetaGeneratedingotHot@10101
molten.lumiium
bartworks:gt.bwMetaGenerateddust@10102
bartworks:gt.bwMetaGeneratedingotHot@10102
molten.artherium-sn
bartworks:gt.bwMetaGenerateddust@10103
bartworks:gt.bwMetaGeneratedingotHot@10103
molten.tanmolyium beta-c
bartworks:gt.bwMetaGenerateddust@10104
bartworks:gt.bwMetaGeneratedingotHot@10104
molten.dalisenite
bartworks:gt.bwMetaGenerateddust@10105
bartworks:gt.bwMetaGeneratedingotHot@10105
molten.hikarium
bartworks:gt.bwMetaGenerateddust@10106
bartworks:gt.bwMetaGeneratedingotHot@10106
molten.tairitsu
bartworks:gt.bwMetaGenerateddust@10109
bartworks:gt.bwMetaGeneratedingotHot@10109
molten.precious metals alloy
bartworks:gt.bwMetaGenerateddust@10110
bartworks:gt.bwMetaGeneratedingotHot@10110
molten.enriched naquadah alloy
bartworks:gt.bwMetaGenerateddust@10111
bartworks:gt.bwMetaGeneratedingotHot@10111
molten.metastable oganesson
bartworks:gt.bwMetaGeneratedingotHot@10112
molten.shirabon
bartworks:gt.bwMetaGenerateddust@11005
gregtech:gt.integrated_circuit@12
bartworks:gt.bwMetaGenerateddustTiny@11006
bartworks:gt.bwMetaGeneratedingotHot@11000
iodine
molten.hafnium
gregtech:gt.integrated_circuit@13
bartworks:gt.bwMetaGenerateddust@11006
bartworks:gt.bwMetaGeneratedingotHot@3
molten.zirconium
zirconium tetrachloride solution
bartworks:gt.bwMetaGenerateddust@43
bartworks:gt.bwMetaGeneratedingotHot@43
molten.bartimaeusnek
bartworks:gt.bwMetaGenerateddust@64
bartworks:gt.bwMetaGeneratedingotHot@64
molten.ruthenium
bartworks:gt.bwMetaGenerateddust@78
bartworks:gt.bwMetaGeneratedingotHot@78
molten.rhodium
bartworks:gt.bwMetaGenerateddust@88
bartworks:gt.bwMetaGeneratedingotHot@88
molten.rhodium-plated palladium
bartworks:gt.bwMetaGenerateddust@90
bartworks:gt.bwMetaGeneratedingotHot@90
molten.ruridit
bartworks:gt.bwMetaGenerateddust@92
bartworks:gt.bwMetaGeneratedingotHot@92
molten.high durability compound steel
bartworks:gt.bwMetaGenerateddust@96
bartworks:gt.bwMetaGeneratedingotHot@96
molten.ademic steel
dreamcraft:CokeOvenBrick@0
dreamcraft:InfernalBrick@0
dreamcraft:AdvancedCokeOvenBrick@0
dreamcraft:UncookedSlush@0
dreamcraft:GlowingMarshmallow@0
minecraft:netherbrick@0
dreamcraft:HotNetherrackBrick@0
TConstruct:materials@12
gregtech:gt.metaitem.01@11019
molten.aluminium
gregtech:gt.metaitem.01@2019
gregtech:gt.metaitem.01@2699
carbondioxide
gregtech:gt.metaitem.01@2837
gregtech:gt.metaitem.01@11020
gregtech:gt.metaitem.01@2815
molten.silicon
GalacticraftMars:item.itemBasicAsteroids@4
gregtech:gt.metaitem.01@11028
molten.titanium
gregtech:gt.metaitem.01@11030
molten.chrome
gregtech:gt.metaitem.01@2033
gregtech:gt.metaitem.01@11033
molten.cobalt
gregtech:gt.metaitem.01@2551
gregtech:gt.blockores2@3906
gregtech:gt.metaitem.01@2622
gregtech:gt.metaitem.01@11034
gregtech:gt.metaitem.01@2816
molten.nickel
gregtech:gt.metaitem.01@2823
gregtech:gt.blockores2@4906
gregtech:gt.blockores2@5906
gregtech:gt.blockores2@6906
gregtech:gt.blockores2@7906
gregtech:gt.blockores2@906
gregtech:gt.blockores3@1906
gregtech:gt.blockores3@2906
gregtech:gt.blockores3@3906
gregtech:gt.blockores3@4906
gregtech:gt.blockores3@5906
gregtech:gt.blockores3@6906
gregtech:gt.blockores3@7906
gregtech:gt.blockores3@906
gregtech:gt.blockores4@1906
gregtech:gt.blockores4@2906
gregtech:gt.blockores4@3906
gregtech:gt.blockores4@4906
gregtech:gt.blockores4@5906
gregtech:gt.blockores4@6906
gregtech:gt.blockores4@7906
gregtech:gt.blockores4@906
gregtech:gt.blockores5@1906
gregtech:gt.blockores5@906
gregtech:gt.blockores6@1906
gregtech:gt.blockores6@2906
gregtech:gt.blockores6@3906
gregtech:gt.blockores6@4906
gregtech:gt.blockores6@5906
gregtech:gt.blockores6@6906
gregtech:gt.blockores6@7906
gregtech:gt.blockores6@906
gregtech:gt.blockores7@1906
gregtech:gt.blockores7@2906
gregtech:gt.blockores7@3906
gregtech:gt.blockores7@4906
gregtech:gt.blockores7@5906
gregtech:gt.blockores7@6906
gregtech:gt.blockores7@906
gregtech:gt.metaitem.03@5906
gregtech:gt.metaitem.01@2549
gregtech:gt.metaitem.01@2906
gregtech:gt.blockores2@1906
gregtech:gt.blockores2@2906
gregtech:gt.metaitem.01@2546
gregtech:gt.metaitem.01@11035
molten.copper
gregtech:gt.metaitem.01@2871
gregtech:gt.metaitem.01@2550
gregtech:gt.metaitem.01@11036
gregtech:gt.metaitem.01@2552
gregtech:gt.metaitem.01@11039
molten.arsenic
gregtech:gt.metaitem.01@2824
gregtech:gt.metaitem.01@11057
molten.tin
gregtech:gt.metaitem.01@2937
gregtech:gt.metaitem.01@2547
gregtech:gt.metaitem.01@11058
molten.antimony
gregtech:gt.metaitem.01@2064
gregtech:gt.metaitem.01@11064
molten.lanthanum
gregtech:gt.metaitem.01@2065
molten.cerium
gregtech:gt.metaitem.01@2066
gregtech:gt.metaitem.01@11066
molten.praseodymium
gregtech:gt.metaitem.01@2067
gregtech:gt.metaitem.01@11067
molten.neodymium
gregtech:gt.metaitem.01@2356
gregtech:gt.metaitem.01@2068
gregtech:gt.metaitem.01@11068
molten.promethium
gregtech:gt.metaitem.01@2069
gregtech:gt.metaitem.01@11069
molten.samarium
gregtech:gt.metaitem.01@2399
gregtech:gt.metaitem.01@2070
gregtech:gt.metaitem.01@11070
molten.europium
gregtech:gt.metaitem.01@2071
gregtech:gt.metaitem.01@11071
molten.gadolinium
gregtech:gt.metaitem.01@2072
gregtech:gt.metaitem.01@11072
molten.terbium
gregtech:gt.metaitem.01@2073
gregtech:gt.metaitem.01@11073
molten.dysprosium
gregtech:gt.metaitem.01@2074
gregtech:gt.metaitem.01@11074
molten.holmium
gregtech:gt.metaitem.01@2077
gregtech:gt.metaitem.01@11077
molten.ytterbium
gregtech:gt.integrated_circuit@17
gregtech:gt.metaitem.01@5089
gregtech:gt.metaitem.01@11089
gregtech:gt.metaitem.01@9059
molten.lead
molten.tellurium
gregtech:gt.metaitem.01@2553
gregtech:gt.metaitem.01@2918
gregtech:gt.metaitem.01@11304
gregtech:gt.metaitem.01@2375
molten.castiron
gregtech:gt.metaitem.01@2305
gregtech:gt.metaitem.01@11305
molten.steel
gregtech:gt.metaitem.01@2355
gregtech:gt.metaitem.01@2304
gregtech:gt.metaitem.01@2306
gregtech:gt.metaitem.01@11306
molten.stainlesssteel
gregtech:gt.blockores2@307
gregtech:gt.metaitem.01@11307
molten.pigiron
gregtech:gt.blockores2@3307
gregtech:gt.blockores2@4307
gregtech:gt.blockores2@5307
gregtech:gt.blockores2@6307
gregtech:gt.blockores2@7307
gregtech:gt.blockores3@1307
gregtech:gt.blockores3@2307
gregtech:gt.blockores3@307
gregtech:gt.blockores3@3307
gregtech:gt.blockores3@4307
gregtech:gt.blockores3@5307
gregtech:gt.blockores3@6307
gregtech:gt.blockores3@7307
gregtech:gt.blockores4@1307
gregtech:gt.blockores4@2307
gregtech:gt.blockores4@307
gregtech:gt.blockores4@3307
gregtech:gt.blockores4@4307
gregtech:gt.blockores4@5307
gregtech:gt.blockores4@6307
gregtech:gt.blockores4@7307
gregtech:gt.blockores5@1307
gregtech:gt.blockores5@307
gregtech:gt.blockores6@1307
gregtech:gt.blockores6@2307
gregtech:gt.blockores6@307
gregtech:gt.blockores6@3307
gregtech:gt.blockores6@4307
gregtech:gt.blockores6@5307
gregtech:gt.blockores6@6307
gregtech:gt.blockores6@7307
gregtech:gt.blockores7@1307
gregtech:gt.blockores7@2307
gregtech:gt.blockores7@307
gregtech:gt.blockores7@3307
gregtech:gt.blockores7@4307
gregtech:gt.blockores7@5307
gregtech:gt.blockores7@6307
gregtech:gt.metaitem.03@5307
gregtech:gt.blockores2@1307
gregtech:gt.blockores2@2307
gregtech:gt.metaitem.01@2334
gregtech:gt.metaitem.01@11334
molten.blacksteel
gregtech:gt.metaitem.01@2335
gregtech:gt.metaitem.01@11335
molten.damascussteel
gregtech:gt.metaitem.01@2337
gregtech:gt.metaitem.01@11337
molten.shadowsteel
gregtech:gt.metaitem.01@2336
gregtech:gt.metaitem.01@2340
gregtech:gt.metaitem.01@11340
molten.meteoriciron
GalaxySpace:ceresblocks@3
gregtech:gt.blockores2@3340
gregtech:gt.blockores2@340
gregtech:gt.blockores2@4340
gregtech:gt.blockores2@5340
gregtech:gt.blockores2@6340
gregtech:gt.blockores2@7340
gregtech:gt.blockores3@1340
gregtech:gt.blockores3@2340
gregtech:gt.blockores3@3340
gregtech:gt.blockores3@340
gregtech:gt.blockores3@4340
gregtech:gt.blockores3@5340
gregtech:gt.blockores3@6340
gregtech:gt.blockores3@7340
gregtech:gt.blockores4@1340
gregtech:gt.blockores4@2340
gregtech:gt.blockores4@3340
gregtech:gt.blockores4@340
gregtech:gt.blockores4@4340
gregtech:gt.blockores4@5340
gregtech:gt.blockores4@6340
gregtech:gt.blockores4@7340
gregtech:gt.blockores5@1340
gregtech:gt.blockores5@340
gregtech:gt.blockores6@1340
gregtech:gt.blockores6@2340
gregtech:gt.blockores6@3340
gregtech:gt.blockores6@340
gregtech:gt.blockores6@4340
gregtech:gt.blockores6@5340
gregtech:gt.blockores6@6340
gregtech:gt.blockores6@7340
gregtech:gt.blockores7@1340
gregtech:gt.blockores7@2340
gregtech:gt.blockores7@3340
gregtech:gt.blockores7@340
gregtech:gt.blockores7@4340
gregtech:gt.blockores7@5340
gregtech:gt.blockores7@6340
gregtech:gt.metaitem.03@5340
gregtech:gt.blockores2@1340
gregtech:gt.blockores2@2340
gregtech:gt.metaitem.01@11341
molten.meteoricsteel
gregtech:gt.metaitem.01@2341
gregtech:gt.metaitem.01@11345
molten.annealedcopper
gregtech:gt.metaitem.01@2348
gregtech:gt.metaitem.01@11348
molten.redsteel
gregtech:gt.metaitem.01@2349
gregtech:gt.metaitem.01@11349
molten.bluesteel
gregtech:gt.metaitem.01@2350
gregtech:gt.metaitem.01@11350
molten.sterlingsilver
gregtech:gt.metaitem.01@2351
gregtech:gt.metaitem.01@11351
molten.rosegold
gregtech:gt.metaitem.01@2353
gregtech:gt.metaitem.01@11353
molten.bismuthbronze
gregtech:gt.metaitem.01@2365
gregtech:gt.metaitem.01@11365
molten.electricalsteel
gregtech:gt.metaitem.01@2366
gregtech:gt.metaitem.01@11366
molten.energeticalloy
gregtech:gt.metaitem.01@2369
gregtech:gt.metaitem.01@11369
molten.conductiveiron
gregtech:gt.metaitem.01@2371
gregtech:gt.metaitem.01@11371
molten.vanadiumsteel
gregtech:gt.metaitem.01@2378
gregtech:gt.metaitem.01@11378
molten.pulsatingiron
gregtech:gt.metaitem.01@2379
gregtech:gt.metaitem.01@11379
molten.soularium
gregtech:gt.metaitem.01@2381
gregtech:gt.metaitem.01@11381
molten.redstonealloy
gregtech:gt.metaitem.01@2382
gregtech:gt.metaitem.01@11382
molten.ardite
StevesCarts:ModuleComponents@21
gregtech:gt.metaitem.01@11383
molten.reinforced
gregtech:gt.metaitem.01@2383
gregtech:gt.metaitem.01@2392
gregtech:gt.metaitem.01@11392
molten.duralumin
gregtech:gt.metaitem.01@2401
gregtech:gt.metaitem.01@11401
molten.endsteel
gregtech:gt.metaitem.01@2407
gregtech:gt.metaitem.01@11407
molten.energeticsilver
gregtech:gt.metaitem.01@2612
gregtech:gt.metaitem.01@11613
molten.nickelzincferrite
gregtech:gt.metaitem.01@2613
gregtech:gt.metaitem.01@2034
gregtech:gt.metaitem.01@11772
molten.nickelaluminide
gregtech:gt.metaitem.01@2980
gregtech:gt.metaitem.01@11980
molten.galliumarsenide
gregtech:gt.metaitem.01@2987
gregtech:gt.metaitem.01@11987
molten.pentacadmiummagnesiumhexaoxid
gregtech:gt.metaitem.01@2020
gregtech:gt.metaitem.01@12020
gregtech:gt.metaitem.01@2027
gregtech:gt.metaitem.01@12027
molten.scandium
gregtech:gt.metaitem.01@2028
gregtech:gt.metaitem.01@12028
titaniumtetrachloride
gregtech:gt.metaitem.01@12029
molten.vanadium
gregtech:gt.metaitem.01@2045
gregtech:gt.metaitem.01@12045
molten.yttrium
gregtech:gt.metaitem.01@2047
gregtech:gt.metaitem.01@12047
molten.niobium
gregtech:gt.metaitem.01@2052
gregtech:gt.metaitem.01@12052
molten.palladium
gregtech:gt.metaitem.01@2075
gregtech:gt.metaitem.01@12075
molten.erbium
gregtech:gt.metaitem.01@2076
gregtech:gt.metaitem.01@12076
molten.thulium
gregtech:gt.metaitem.01@2078
gregtech:gt.metaitem.01@12078
molten.lutetium
gregtech:gt.metaitem.01@2080
gregtech:gt.metaitem.01@12080
molten.tantalum
gregtech:gt.metaitem.01@2081
gregtech:gt.metaitem.01@12081
molten.tungsten
gregtech:gt.metaitem.01@2083
gregtech:gt.metaitem.01@12083
molten.osmium
gregtech:gt.metaitem.01@2084
gregtech:gt.metaitem.01@12084
molten.iridium
dreamcraft:RawNeutronium@0
gregtech:gt.metaitem.01@12129
molten.neutronium
gregtech:gt.metaitem.01@2131
gregtech:gt.metaitem.01@12131
molten.superconductoruivbase
gregtech:gt.metaitem.01@2134
gregtech:gt.metaitem.01@12134
molten.superconductorumvbase
gregtech:gt.metaitem.01@2143
gregtech:gt.metaitem.01@12143
molten.magmatter
gregtech:gt.metaitem.01@2189
gregtech:gt.metaitem.01@12189
molten.shijima
gregtech:gt.metaitem.01@2190
gregtech:gt.metaitem.01@12190
molten.churitsu
gregtech:gt.metaitem.01@2202
gregtech:gt.metaitem.01@12202
molten.terrasteel
gregtech:gt.metaitem.01@2203
gregtech:gt.metaitem.01@12203
molten.elvenelementium
gregtech:gt.metaitem.01@2311
gregtech:gt.metaitem.01@12311
molten.nichrome
gregtech:gt.metaitem.01@2312
gregtech:gt.metaitem.01@12312
molten.kanthal
gregtech:gt.metaitem.01@2316
gregtech:gt.metaitem.01@12316
molten.tungstensteel
gregtech:gt.metaitem.01@2317
gregtech:gt.metaitem.01@12317
molten.osmiridium
gregtech:gt.metaitem.01@2318
gregtech:gt.metaitem.01@12318
molten.sunnarium
gregtech:gt.metaitem.01@2319
gregtech:gt.metaitem.01@12319
molten.adamantium
gregtech:gt.metaitem.01@2320
gregtech:gt.metaitem.01@12320
molten.electrumflux
gregtech:gt.metaitem.01@2321
gregtech:gt.metaitem.01@12321
molten.enderium
gregtech:gt.metaitem.01@2324
gregtech:gt.metaitem.01@12324
molten.naquadah
bartworks:gt.bwMetaGenerateddust@10063
gregtech:gt.metaitem.01@2325
gregtech:gt.metaitem.01@12325
molten.naquadahalloy
gregtech:gt.metaitem.01@12326
molten.naquadahenriched
bartworks:gt.bwMetaGenerateddust@10071
gregtech:gt.metaitem.01@2036
bartworks:gt.bwMetaGenerateddust@84
gregtech:gt.metaitem.01@12327
molten.naquadria
bartworks:gt.bwMetaGenerateddust@10078
bartworks:gt.bwMetaGenerateddust@10108
gregtech:gt.metaitem.01@2329
gregtech:gt.metaitem.01@12329
molten.tritanium
gregtech:gt.metaitem.01@2331
gregtech:gt.metaitem.01@12331
molten.mithril
gregtech:gt.metaitem.01@12336
molten.shadowiron
gregtech:gt.metaitem.01@2344
gregtech:gt.metaitem.01@12344
molten.ultimet
gregtech:gt.metaitem.01@2352
gregtech:gt.metaitem.01@12352
molten.blackbronze
gregtech:gt.metaitem.01@2357
gregtech:gt.metaitem.01@12357
molten.vanadiumgallium
gregtech:gt.metaitem.01@2358
gregtech:gt.metaitem.01@12358
molten.yttriumbariumcuprate
gregtech:gt.metaitem.01@2359
gregtech:gt.metaitem.01@12359
molten.niobiumnitride
gregtech:gt.metaitem.01@2360
gregtech:gt.metaitem.01@12360
molten.niobiumtitanium
gregtech:gt.metaitem.01@2367
gregtech:gt.metaitem.01@12367
molten.vibrantalloy
gregtech:gt.metaitem.01@2368
gregtech:gt.metaitem.01@12368
molten.shadow
gregtech:gt.metaitem.01@2370
gregtech:gt.metaitem.01@12370
molten.tungstencarbide
gregtech:gt.metaitem.01@2372
gregtech:gt.metaitem.01@12372
molten.hssg
gregtech:gt.metaitem.01@2373
gregtech:gt.metaitem.01@12373
molten.hsse
gregtech:gt.metaitem.01@2374
gregtech:gt.metaitem.01@12374
molten.hsss
gregtech:gt.metaitem.01@2380
gregtech:gt.metaitem.01@12380
molten.enderiumbase
StevesCarts:ModuleComponents@46
gregtech:gt.metaitem.01@12384
molten.galgadorian
gregtech:gt.metaitem.01@2384
StevesCarts:ModuleComponents@48
gregtech:gt.metaitem.01@12385
molten.enhancedgalgadorian
gregtech:gt.metaitem.01@2385
gregtech:gt.metaitem.01@2386
gregtech:gt.metaitem.01@12386
molten.manyullyn
gregtech:gt.metaitem.01@2387
gregtech:gt.metaitem.01@12387
molten.mytryl
gregtech:gt.metaitem.01@2388
gregtech:gt.metaitem.01@12388
molten.blackplutonium
gregtech:gt.metaitem.01@2391
gregtech:gt.metaitem.01@12391
molten.quantium
gregtech:gt.metaitem.01@2393
gregtech:gt.metaitem.01@12393
molten.oriharukon
gregtech:gt.metaitem.01@2394
gregtech:gt.metaitem.01@12394
molten.infinitycatalyst
gregtech:gt.metaitem.01@2395
gregtech:gt.metaitem.01@12395
molten.bedrockium
gregtech:gt.metaitem.01@2397
gregtech:gt.metaitem.01@12397
molten.infinity
gregtech:gt.metaitem.01@2398
gregtech:gt.metaitem.01@12398
molten.mysteriouscrystal
gregtech:gt.metaitem.01@2403
gregtech:gt.metaitem.01@12403
molten.crystallinealloy
gregtech:gt.metaitem.01@2404
gregtech:gt.metaitem.01@12404
molten.melodicalloy
gregtech:gt.metaitem.01@2405
gregtech:gt.metaitem.01@12405
molten.stellaralloy
gregtech:gt.metaitem.01@2406
gregtech:gt.metaitem.01@12406
molten.crystallinepinkslime
gregtech:gt.metaitem.01@2408
gregtech:gt.metaitem.01@12408
molten.vividalloy
gregtech:gt.metaitem.01@2485
gregtech:gt.metaitem.01@12485
molten.alduorite
gregtech:gt.metaitem.01@2489
gregtech:gt.metaitem.01@12489
molten.vulcanite
gregtech:gt.metaitem.01@2576
gregtech:gt.metaitem.01@12576
molten.tpvalloy
gregtech:gt.metaitem.01@2581
gregtech:gt.metaitem.01@12581
molten.celestialtungsten
molten.transcendentmetal
gregtech:gt.metaitem.01@2582
gregtech:gt.metaitem.01@12582
molten.enrichedholmium
gregtech:gt.metaitem.01@2829
gregtech:gt.metaitem.01@12829
molten.deepiron
gregtech:gt.metaitem.01@2856
gregtech:gt.metaitem.01@12856
molten.siliconsolargrade
gregtech:gt.metaitem.01@2868
gregtech:gt.metaitem.01@12868
molten.trinium
gregtech:gt.metaitem.01@2884
gregtech:gt.metaitem.01@12884
molten.desh
gregtech:gt.metaitem.01@2912
gregtech:gt.metaitem.01@12912
molten.chrysotile
gregtech:gt.metaitem.01@2951
gregtech:gt.metaitem.01@12951
molten.vyroxeres
gregtech:gt.metaitem.01@2952
gregtech:gt.metaitem.01@12952
molten.ceruclase
gregtech:gt.metaitem.01@2956
gregtech:gt.metaitem.01@12956
molten.tartarite
gregtech:gt.metaitem.01@2966
gregtech:gt.metaitem.01@12966
molten.orichalcum
gregtech:gt.metaitem.01@2974
gregtech:gt.metaitem.01@12974
molten.superconductoruevbase
DraconicEvolution:draconiumDust@0
gregtech:gt.metaitem.01@12975
gregtech:gt.metaitem.01@2976
gregtech:gt.metaitem.01@12976
molten.draconiumawakened
gregtech:gt.metaitem.01@2978
gregtech:gt.metaitem.01@12978
molten.ichorium
gregtech:gt.metaitem.01@2982
gregtech:gt.metaitem.01@12982
molten.cosmicneutronium
gregtech:gt.metaitem.01@2985
gregtech:gt.metaitem.01@12985
molten.longasssuperconductornameforuhvwire
gregtech:gt.metaitem.01@2986
gregtech:gt.metaitem.01@12986
molten.longasssuperconductornameforuvwire
gregtech:gt.metaitem.01@2988
gregtech:gt.metaitem.01@12988
molten.titaniumonabariumdecacoppereikosaoxid
gregtech:gt.metaitem.01@2989
gregtech:gt.metaitem.01@12989
molten.uraniumtriplatinid
gregtech:gt.metaitem.01@2990
gregtech:gt.metaitem.01@12990
molten.vanadiumtriindinid
gregtech:gt.metaitem.01@2991
gregtech:gt.metaitem.01@12991
molten.tetraindiumditindibariumtitaniumheptacoppertetrakaidekaoxid
gregtech:gt.metaitem.01@2992
gregtech:gt.metaitem.01@12992
molten.tetranaquadahdiindiumhexaplatiumosminid
bartworks:gt.bwMetaGenerateddust@11123
bartworks:gt.bwMetaGenerateddust@11125
calcium fluoride
gregtech:gt.metaitem.01@22323
gregtech:gt.metaitem.03@32246
pyrotheum
gregtech:gt.metaitem.01@22132
gregtech:gt.metaitem.01@2855
gregtech:gt.metaitem.01@2620
sulfurdioxide
gregtech:gt.metaitem.01@2840
gregtech:gt.metaitem.01@547
gregtech:gt.metaitem.01@2945
gregtech:gt.metaitem.01@2834
gregtech:gt.metaitem.01@2548
molten.iron
gregtech:gt.metaitem.01@2909
gregtech:gt.metaitem.01@2839
gregtech:gt.metaitem.01@2827
gregtech:gt.metaitem.01@2830
gregtech:gt.metaitem.01@2564
gregtech:gt.metaitem.01@2565
gregtech:gt.metaitem.01@2934
dilutedsulfuricacid
gregtech:gt.metaitem.01@2502
gregtech:gt.metaitem.01@2698
gregtech:gt.metaitem.01@2696
gregtech:gt.metaitem.01@2695
gregtech:gt.metaitem.01@2754
gregtech:gt.metaitem.01@2775
Railcraft:fuel.coke@0
gregtech:gt.metaitem.01@2022
carbondisulfide
gregtech:gt.integrated_circuit@22
miscutils:itemDustSiliconCarbide@0
gregtech:gt.metaitem.01@1020
gregtech:gt.metaitem.01@2865
bartworks:gt.bwMetaGenerateddust@102
molten.magnesia
unformed fluorophlogopite
gregtech:gt.metaitem.01@2797
gregtech:gt.metaitem.01@2971
gregtech:gt.metaitem.01@17501
gregtech:gt.metaitem.03@32069
gregtech:gt.metaitem.01@32713
gregtech:gt.metaitem.01@17505
cropsnh:materialLeaf@13
gregtech:gt.metaitem.01@5921
sodiumpersulfate
gregtech:gt.metaitem.01@3921
gregtech:gt.metaitem.01@6921
gregtech:gt.metaitem.01@9085
molten.platinum
gregtech:gt.metaitem.01@9324
gregtech:gt.metaitem.03@32191
gregtech:gt.metaitem.03@32030
gregtech:gt.integrated_circuit@3
gregtech:gt.metaitem.01@2021
gregtech:gt.metaitem.03@32031
gregtech:gt.blockmetal9@1
gregtech:gt.metaitem.03@32190
gregtech:gt.metaitem.03@32032
gregtech:gt.metaitem.01@11324
gregtech:gt.metaitem.03@32150
gregtech:gt.metaitem.01@11103
gregtech:gt.metaitem.03@32152
gregtech:gt.metaitem.01@2037
gregtech:gt.metaitem.01@2039
gregtech:gt.metaitem.03@32245
molten.hellishmetal
molten.thaumium
gregtech:gt.comb@169
gregtech:gt.metaitem.03@32254
gregtech:gt.metaitem.03@32253
gregtech:gt.metaitem.03@32723
plasma.infinity
gregtech:gt.metaitem.03@32276
gregtech:gt.metaitem.01@2148
plasma.creon
gregtech:gt.metaitem.03@32762
gtnhlanth:item.substrate_precursor@0
silane-nitrogen plasma mixture
gtnhlanth:item.mask_substrate@0
gtnhlanth:item.masked_mask_substrate@0
gtnhlanth:item.photomask.blank2@0
gregtech:gt.metaitem.01@17030
gregtech:gt.metaitem.01@17086
gregtech:gt.metaitem.01@2017
gtnhlanth:item.etched_mask1@0
gtnhlanth:item.photomask.blank3@0
gregtech:gt.metaitem.01@17890
gregtech:gt.metaitem.01@2470
miscutils:itemDustLithiumHydroxide@0
gtnhlanth:item.photomask.cblank@0
gregtech:gt.blockores2@3834
minecraft:iron_ingot@0
gregtech:gt.blockores2@3870
gregtech:gt.blockores2@3930
gregtech:gt.blockores2@3931
gregtech:gt.blockores2@3935
gregtech:gt.blockores2@3936
gregtech:gt.blockores2@4834
gregtech:gt.blockores2@4870
gregtech:gt.blockores2@4930
gregtech:gt.blockores2@4931
gregtech:gt.blockores2@4935
gregtech:gt.blockores2@4936
gregtech:gt.blockores2@5834
gregtech:gt.blockores2@5870
gregtech:gt.blockores2@5930
gregtech:gt.blockores2@5931
gregtech:gt.blockores2@5935
gregtech:gt.blockores2@5936
gregtech:gt.blockores2@6834
gregtech:gt.blockores2@6870
gregtech:gt.blockores2@6930
gregtech:gt.blockores2@6931
gregtech:gt.blockores2@6935
gregtech:gt.blockores2@6936
gregtech:gt.blockores2@7834
gregtech:gt.blockores2@7870
gregtech:gt.blockores2@7930
gregtech:gt.blockores2@7931
gregtech:gt.blockores2@7935
gregtech:gt.blockores2@7936
gregtech:gt.blockores2@834
gregtech:gt.blockores2@870
gregtech:gt.blockores2@930
gregtech:gt.blockores2@931
gregtech:gt.blockores2@935
gregtech:gt.blockores2@936
gregtech:gt.blockores3@1834
gregtech:gt.blockores3@1870
gregtech:gt.blockores3@1930
gregtech:gt.blockores3@1931
gregtech:gt.blockores3@1935
gregtech:gt.blockores3@1936
gregtech:gt.blockores3@2834
gregtech:gt.blockores3@2870
gregtech:gt.blockores3@2930
gregtech:gt.blockores3@2931
gregtech:gt.blockores3@2935
gregtech:gt.blockores3@2936
gregtech:gt.blockores3@3834
gregtech:gt.blockores3@3870
gregtech:gt.blockores3@3930
gregtech:gt.blockores3@3931
gregtech:gt.blockores3@3935
gregtech:gt.blockores3@3936
gregtech:gt.blockores3@4834
gregtech:gt.blockores3@4870
gregtech:gt.blockores3@4930
gregtech:gt.blockores3@4931
gregtech:gt.blockores3@4935
gregtech:gt.blockores3@4936
gregtech:gt.blockores3@5834
gregtech:gt.blockores3@5870
gregtech:gt.blockores3@5930
gregtech:gt.blockores3@5931
gregtech:gt.blockores3@5935
gregtech:gt.blockores3@5936
gregtech:gt.blockores3@6834
gregtech:gt.blockores3@6870
gregtech:gt.blockores3@6930
gregtech:gt.blockores3@6931
gregtech:gt.blockores3@6935
gregtech:gt.blockores3@6936
gregtech:gt.blockores3@7834
gregtech:gt.blockores3@7870
gregtech:gt.blockores3@7930
gregtech:gt.blockores3@7931
gregtech:gt.blockores3@7935
gregtech:gt.blockores3@7936
gregtech:gt.blockores3@834
gregtech:gt.blockores3@870
gregtech:gt.blockores3@930
gregtech:gt.blockores3@931
gregtech:gt.blockores3@935
gregtech:gt.blockores3@936
gregtech:gt.blockores4@1834
gregtech:gt.blockores4@1870
gregtech:gt.blockores4@1930
gregtech:gt.blockores4@1931
gregtech:gt.blockores4@1935
gregtech:gt.blockores4@1936
gregtech:gt.blockores4@2834
gregtech:gt.blockores4@2870
gregtech:gt.blockores4@2930
gregtech:gt.blockores4@2931
gregtech:gt.blockores4@2935
gregtech:gt.blockores4@2936
gregtech:gt.blockores4@3834
gregtech:gt.blockores4@3870
gregtech:gt.blockores4@3930
gregtech:gt.blockores4@3931
gregtech:gt.blockores4@3935
gregtech:gt.blockores4@3936
gregtech:gt.blockores4@4834
gregtech:gt.blockores4@4870
gregtech:gt.blockores4@4930
gregtech:gt.blockores4@4931
gregtech:gt.blockores4@4935
gregtech:gt.blockores4@4936
gregtech:gt.blockores4@5834
gregtech:gt.blockores4@5870
gregtech:gt.blockores4@5930
gregtech:gt.blockores4@5931
gregtech:gt.blockores4@5935
gregtech:gt.blockores4@5936
gregtech:gt.blockores4@6834
gregtech:gt.blockores4@6870
gregtech:gt.blockores4@6930
gregtech:gt.blockores4@6931
gregtech:gt.blockores4@6935
gregtech:gt.blockores4@6936
gregtech:gt.blockores4@7834
gregtech:gt.blockores4@7870
gregtech:gt.blockores4@7930
gregtech:gt.blockores4@7931
gregtech:gt.blockores4@7935
gregtech:gt.blockores4@7936
gregtech:gt.blockores4@834
gregtech:gt.blockores4@870
gregtech:gt.blockores4@930
gregtech:gt.blockores4@931
gregtech:gt.blockores4@935
gregtech:gt.blockores4@936
gregtech:gt.blockores5@1834
gregtech:gt.blockores5@1870
gregtech:gt.blockores5@1930
gregtech:gt.blockores5@1931
gregtech:gt.blockores5@1935
gregtech:gt.blockores5@1936
gregtech:gt.blockores5@834
gregtech:gt.blockores5@870
gregtech:gt.blockores5@930
gregtech:gt.blockores5@931
gregtech:gt.blockores5@935
gregtech:gt.blockores5@936
gregtech:gt.blockores6@1834
gregtech:gt.blockores6@1870
gregtech:gt.blockores6@1930
gregtech:gt.blockores6@1931
gregtech:gt.blockores6@1935
gregtech:gt.blockores6@1936
gregtech:gt.blockores6@2834
gregtech:gt.blockores6@2870
gregtech:gt.blockores6@2930
gregtech:gt.blockores6@2931
gregtech:gt.blockores6@2935
gregtech:gt.blockores6@2936
gregtech:gt.blockores6@3834
gregtech:gt.blockores6@3870
gregtech:gt.blockores6@3930
gregtech:gt.blockores6@3931
gregtech:gt.blockores6@3935
gregtech:gt.blockores6@3936
gregtech:gt.blockores6@4834
gregtech:gt.blockores6@4870
gregtech:gt.blockores6@4930
gregtech:gt.blockores6@4931
gregtech:gt.blockores6@4935
gregtech:gt.blockores6@4936
gregtech:gt.blockores6@5834
gregtech:gt.blockores6@5870
gregtech:gt.blockores6@5930
gregtech:gt.blockores6@5931
gregtech:gt.blockores6@5935
gregtech:gt.blockores6@5936
gregtech:gt.blockores6@6834
gregtech:gt.blockores6@6870
gregtech:gt.blockores6@6930
gregtech:gt.blockores6@6931
gregtech:gt.blockores6@6935
gregtech:gt.blockores6@6936
gregtech:gt.blockores6@7834
gregtech:gt.blockores6@7870
gregtech:gt.blockores6@7930
gregtech:gt.blockores6@7931
gregtech:gt.blockores6@7935
gregtech:gt.blockores6@7936
gregtech:gt.blockores6@834
gregtech:gt.blockores6@870
gregtech:gt.blockores6@930
gregtech:gt.blockores6@931
gregtech:gt.blockores6@935
gregtech:gt.blockores6@936
gregtech:gt.blockores7@1834
gregtech:gt.blockores7@1870
gregtech:gt.blockores7@1930
gregtech:gt.blockores7@1931
gregtech:gt.blockores7@1935
gregtech:gt.blockores7@1936
gregtech:gt.blockores7@2834
gregtech:gt.blockores7@2870
gregtech:gt.blockores7@2930
gregtech:gt.blockores7@2931
gregtech:gt.blockores7@2935
gregtech:gt.blockores7@2936
gregtech:gt.blockores7@3834
gregtech:gt.blockores7@3870
gregtech:gt.blockores7@3930
gregtech:gt.blockores7@3931
gregtech:gt.blockores7@3935
gregtech:gt.blockores7@3936
gregtech:gt.blockores7@4834
gregtech:gt.blockores7@4870
gregtech:gt.blockores7@4930
gregtech:gt.blockores7@4931
gregtech:gt.blockores7@4935
gregtech:gt.blockores7@4936
gregtech:gt.blockores7@5834
gregtech:gt.blockores7@5870
gregtech:gt.blockores7@5930
gregtech:gt.blockores7@5931
gregtech:gt.blockores7@5935
gregtech:gt.blockores7@5936
gregtech:gt.blockores7@6834
gregtech:gt.blockores7@6870
gregtech:gt.blockores7@6930
gregtech:gt.blockores7@6931
gregtech:gt.blockores7@6935
gregtech:gt.blockores7@6936
gregtech:gt.blockores7@834
gregtech:gt.blockores7@870
gregtech:gt.blockores7@930
gregtech:gt.blockores7@931
gregtech:gt.blockores7@935
gregtech:gt.blockores7@936
gregtech:gt.metaitem.03@5834
gregtech:gt.metaitem.03@5870
gregtech:gt.metaitem.03@5930
gregtech:gt.metaitem.03@5931
gregtech:gt.metaitem.03@5935
gregtech:gt.metaitem.03@5936
gregtech:gt.metaitem.01@2870
gregtech:gt.metaitem.01@2917
gregtech:gt.metaitem.01@2930
gregtech:gt.metaitem.01@2931
gregtech:gt.metaitem.01@2935
gregtech:gt.metaitem.01@2936
GalacticraftAmunRa:tile.basaltMultiOre@6
GalacticraftAmunRa:tile.hardClayMultiOre@5
GalacticraftMars:tile.asteroidsBlock@5
GalacticraftMars:tile.mars@3
GalaxySpace:barnardaEoreiron@0
GalaxySpace:mercuryblocks@4
GalaxySpace:mirandablocks@3
TConstruct:GravelOre@0
etfuturum:deepslate_iron_ore@0
gregtech:gt.blockores2@3032
gregtech:gt.blockores2@32
gregtech:gt.blockores2@4032
gregtech:gt.blockores2@5032
gregtech:gt.blockores2@6032
gregtech:gt.blockores2@7032
gregtech:gt.blockores3@1032
gregtech:gt.blockores3@2032
gregtech:gt.blockores3@3032
gregtech:gt.blockores3@32
gregtech:gt.blockores3@4032
gregtech:gt.blockores3@5032
gregtech:gt.blockores3@6032
gregtech:gt.blockores3@7032
gregtech:gt.blockores4@1032
gregtech:gt.blockores4@2032
gregtech:gt.blockores4@3032
gregtech:gt.blockores4@32
gregtech:gt.blockores4@4032
gregtech:gt.blockores4@5032
gregtech:gt.blockores4@6032
gregtech:gt.blockores4@7032
gregtech:gt.blockores5@1032
gregtech:gt.blockores5@32
gregtech:gt.blockores6@1032
gregtech:gt.blockores6@2032
gregtech:gt.blockores6@3032
gregtech:gt.blockores6@32
gregtech:gt.blockores6@4032
gregtech:gt.blockores6@5032
gregtech:gt.blockores6@6032
gregtech:gt.blockores6@7032
gregtech:gt.blockores7@1032
gregtech:gt.blockores7@2032
gregtech:gt.blockores7@3032
gregtech:gt.blockores7@32
gregtech:gt.blockores7@4032
gregtech:gt.blockores7@5032
gregtech:gt.blockores7@6032
gregtech:gt.metaitem.03@5032
minecraft:iron_ore@0
gregtech:gt.blockores2@1834
gregtech:gt.blockores2@1870
gregtech:gt.blockores2@1930
gregtech:gt.blockores2@1931
gregtech:gt.blockores2@1935
gregtech:gt.blockores2@1936
gregtech:gt.blockores2@2834
gregtech:gt.blockores2@2870
gregtech:gt.blockores2@2930
gregtech:gt.blockores2@2931
gregtech:gt.blockores2@2935
gregtech:gt.blockores2@2936
gregtech:gt.blockores2@1032
gregtech:gt.blockores2@2032
miscutils:itemDustZrCl4@0
miscutils:itemDustCookedZrCl4@0
miscutils:itemDustBerylliumFluoride@0
miscutils:itemDustLithiumFluoride@0
miscutils:itemDustLi2BeF4@0
miscutils:itemDustAbyssalAlloy@0
miscutils:itemHotIngotAbyssalAlloy@0
molten.abyssalalloy
miscutils:itemDustArcanite@0
miscutils:itemHotIngotArcanite@0
molten.arcanite
miscutils:itemDustArceusAlloy2B@0
miscutils:itemHotIngotArceusAlloy2B@0
molten.arceusalloy2b
miscutils:itemDustAstralTitanium@0
miscutils:itemHotIngotAstralTitanium@0
molten.astraltitanium
miscutils:itemDustBotmium@0
miscutils:itemHotIngotBotmium@0
molten.botmium
miscutils:itemDustCelestialTungsten@0
miscutils:itemHotIngotCelestialTungsten@0
miscutils:itemDustCinobiteA243@0
miscutils:itemHotIngotCinobiteA243@0
molten.cinobitea243
miscutils:itemDustDragonblood@0
miscutils:itemHotIngotDragonblood@0
molten.dragonblood
miscutils:itemDustEnergyCrystal@0
miscutils:itemHotIngotEnergyCrystal@0
molten.energycrystal
miscutils:itemDustGrisium@0
miscutils:itemHotIngotGrisium@0
molten.grisium
miscutils:itemDustHS188A@0
miscutils:itemHotIngotHS188A@0
molten.hs188a
miscutils:itemDustHastelloyC276@0
miscutils:itemHotIngotHastelloyC276@0
molten.hastelloyc276
miscutils:itemDustHastelloyN@0
miscutils:itemHotIngotHastelloyN@0
molten.hastelloyn
miscutils:itemDustHastelloyW@0
miscutils:itemHotIngotHastelloyW@0
molten.hastelloyw
miscutils:itemDustHastelloyX@0
miscutils:itemHotIngotHastelloyX@0
molten.hastelloyx
miscutils:itemDustHeLiCoPtEr@0
miscutils:itemHotIngotHeLiCoPtEr@0
molten.helicopter
miscutils:itemDustHypogen@0
miscutils:itemHotIngotHypogen@0
molten.hypogen
miscutils:itemDustIncoloy020@0
miscutils:itemHotIngotIncoloy020@0
molten.incoloy020
miscutils:itemDustIncoloyDS@0
miscutils:itemHotIngotIncoloyDS@0
molten.incoloyds
miscutils:itemDustIncoloyMA956@0
miscutils:itemHotIngotIncoloyMA956@0
molten.incoloyma956
miscutils:itemDustInconel625@0
miscutils:itemHotIngotInconel625@0
molten.inconel625
miscutils:itemDustInconel690@0
miscutils:itemHotIngotInconel690@0
molten.inconel690
miscutils:itemDustInconel792@0
miscutils:itemHotIngotInconel792@0
molten.inconel792
miscutils:itemDustLafiumCompound@0
miscutils:itemHotIngotLafiumCompound@0
molten.lafiumcompound
miscutils:itemDustLaurenium@0
miscutils:itemHotIngotLaurenium@0
molten.laurenium
miscutils:itemDustMaragingSteel250@0
miscutils:itemHotIngotMaragingSteel250@0
molten.maragingsteel250
miscutils:itemDustMaragingSteel300@0
miscutils:itemHotIngotMaragingSteel300@0
molten.maragingsteel300
miscutils:itemDustMaragingSteel350@0
miscutils:itemHotIngotMaragingSteel350@0
molten.maragingsteel350
miscutils:itemDustNiobiumCarbide@0
miscutils:itemHotIngotNiobiumCarbide@0
molten.niobiumcarbide
miscutils:itemDustNitinol60@0
miscutils:itemHotIngotNitinol60@0
molten.nitinol60
miscutils:itemDustOctiron@0
miscutils:itemHotIngotOctiron@0
molten.octiron
miscutils:itemDustPikyonium64B@0
miscutils:itemHotIngotPikyonium64B@0
molten.pikyonium64b
miscutils:itemDustQuantum@0
miscutils:itemHotIngotQuantum@0
molten.quantum
miscutils:itemDustStaballoy@0
miscutils:itemHotIngotStaballoy@0
molten.staballoy
miscutils:itemDustStellite@0
miscutils:itemHotIngotStellite@0
molten.stellite
miscutils:itemDustTalonite@0
miscutils:itemHotIngotTalonite@0
molten.talonite
miscutils:itemDustTantalloy60@0
miscutils:itemHotIngotTantalloy60@0
molten.tantalloy60
miscutils:itemDustTantalloy61@0
miscutils:itemHotIngotTantalloy61@0
molten.tantalloy61
miscutils:itemDustTantalumCarbide@0
miscutils:itemHotIngotTantalumCarbide@0
molten.tantalumcarbide
miscutils:itemDustTitansteel@0
miscutils:itemHotIngotTitansteel@0
molten.titansteel
miscutils:itemDustTriniumNaquadahCarbonite@0
miscutils:itemHotIngotTriniumNaquadahCarbonite@0
molten.triniumnaquadahcarbonite
miscutils:itemDustTriniumTitaniumAlloy@0
miscutils:itemHotIngotTriniumTitaniumAlloy@0
molten.triniumtitaniumalloy
miscutils:itemDustTungstenTitaniumCarbide@0
miscutils:itemHotIngotTungstenTitaniumCarbide@0
molten.tungstentitaniumcarbide
miscutils:itemDustWatertightSteel@0
miscutils:itemHotIngotWatertightSteel@0
molten.watertightsteel
miscutils:itemDustZeron100@0
miscutils:itemHotIngotZeron100@0
molten.zeron100
Avaritia:Resource@4
Avaritia:Resource@6
Botania:manaResource@4
Botania:manaResource@7
bartworks:gt.bwMetaGeneratedingot@10022
bartworks:gt.bwMetaGeneratedingot@10024
bartworks:gt.bwMetaGeneratedingot@10082
bartworks:gt.bwMetaGeneratedingot@10083
bartworks:gt.bwMetaGeneratedingot@10084
bartworks:gt.bwMetaGeneratedingot@10085
bartworks:gt.bwMetaGeneratedingot@10097
bartworks:gt.bwMetaGeneratedingot@10099
bartworks:gt.bwMetaGeneratedingot@10101
bartworks:gt.bwMetaGeneratedingot@10102
bartworks:gt.bwMetaGeneratedingot@10103
bartworks:gt.bwMetaGeneratedingot@10104
bartworks:gt.bwMetaGeneratedingot@10105
bartworks:gt.bwMetaGeneratedingot@10106
bartworks:gt.bwMetaGeneratedingot@10109
bartworks:gt.bwMetaGeneratedingot@10110
bartworks:gt.bwMetaGeneratedingot@10111
bartworks:gt.bwMetaGeneratedingot@10112
bartworks:gt.bwMetaGeneratedingot@11000
bartworks:gt.bwMetaGeneratedingot@3
bartworks:gt.bwMetaGeneratedingot@43
bartworks:gt.bwMetaGeneratedingot@64
bartworks:gt.bwMetaGeneratedingot@78
bartworks:gt.bwMetaGeneratedingot@88
bartworks:gt.bwMetaGeneratedingot@90
bartworks:gt.bwMetaGeneratedingot@92
bartworks:gt.bwMetaGeneratedingot@96
gregtech:gt.metaitem.01@11027
gregtech:gt.metaitem.01@11029
gregtech:gt.metaitem.01@11045
gregtech:gt.metaitem.01@11047
gregtech:gt.metaitem.01@11052
gregtech:gt.metaitem.01@11075
gregtech:gt.metaitem.01@11076
gregtech:gt.metaitem.01@11078
gregtech:gt.metaitem.01@11080
gregtech:gt.metaitem.01@11081
gregtech:gt.metaitem.01@11083
gregtech:gt.metaitem.01@11084
gregtech:gt.metaitem.01@11129
gregtech:gt.metaitem.01@11131
gregtech:gt.metaitem.01@11134
gregtech:gt.metaitem.01@11143
gregtech:gt.metaitem.01@11189
gregtech:gt.metaitem.01@11190
gregtech:gt.metaitem.01@11311
gregtech:gt.metaitem.01@11312
gregtech:gt.metaitem.01@11316
gregtech:gt.metaitem.01@11317
gregtech:gt.metaitem.01@11318
gregtech:gt.metaitem.01@11319
gregtech:gt.metaitem.01@11320
gregtech:gt.metaitem.01@11321
gregtech:gt.metaitem.01@11325
gregtech:gt.metaitem.01@11326
gregtech:gt.metaitem.01@11327
gregtech:gt.metaitem.01@11329
gregtech:gt.metaitem.01@11331
gregtech:gt.metaitem.01@11336
gregtech:gt.metaitem.01@11344
gregtech:gt.metaitem.01@11352
gregtech:gt.metaitem.01@11357
gregtech:gt.metaitem.01@11358
gregtech:gt.metaitem.01@11359
gregtech:gt.metaitem.01@11360
gregtech:gt.metaitem.01@11367
gregtech:gt.metaitem.01@11368
gregtech:gt.metaitem.01@11370
gregtech:gt.metaitem.01@11372
gregtech:gt.metaitem.01@11373
gregtech:gt.metaitem.01@11374
gregtech:gt.metaitem.01@11380
gregtech:gt.metaitem.01@11384
gregtech:gt.metaitem.01@11385
gregtech:gt.metaitem.01@11386
gregtech:gt.metaitem.01@11387
gregtech:gt.metaitem.01@11388
gregtech:gt.metaitem.01@11391
gregtech:gt.metaitem.01@11393
gregtech:gt.metaitem.01@11394
gregtech:gt.metaitem.01@11395
gregtech:gt.metaitem.01@11398
gregtech:gt.metaitem.01@11403
gregtech:gt.metaitem.01@11404
gregtech:gt.metaitem.01@11405
gregtech:gt.metaitem.01@11406
gregtech:gt.metaitem.01@11408
gregtech:gt.metaitem.01@11485
gregtech:gt.metaitem.01@11489
gregtech:gt.metaitem.01@11576
gregtech:gt.metaitem.01@11581
gregtech:gt.metaitem.01@11582
gregtech:gt.metaitem.01@11829
gregtech:gt.metaitem.01@11856
gregtech:gt.metaitem.01@11868
gregtech:gt.metaitem.01@11884
gregtech:gt.metaitem.01@11912
gregtech:gt.metaitem.01@11951
gregtech:gt.metaitem.01@11952
gregtech:gt.metaitem.01@11956
gregtech:gt.metaitem.01@11966
gregtech:gt.metaitem.01@11974
gregtech:gt.metaitem.01@11975
gregtech:gt.metaitem.01@11976
gregtech:gt.metaitem.01@11978
gregtech:gt.metaitem.01@11985
gregtech:gt.metaitem.01@11986
gregtech:gt.metaitem.01@11988
gregtech:gt.metaitem.01@11989
gregtech:gt.metaitem.01@11990
gregtech:gt.metaitem.01@11991
gregtech:gt.metaitem.01@11992
]==]
local melts=[==[
15 144 molten.manasteel
30 144 molten.darksteel
70 144 molten.fierysteel
95 144 molten.extremely unstable naquadah
103 144 molten.lithium chloride
135 144 molten.zn-th alloy
182 144 molten.californium
184 144 molten.calcium
187 144 molten.atomic separation catalyst
192 144 molten.extremely unstable naquadah
194 144 molten.zircaloy-4
197 144 molten.zircaloy-2
200 144 molten.incoloy-903
203 144 molten.adamantium alloy
206 144 molten.mar-m200 steel
210 144 molten.mar-ce-m200 steel
214 144 molten.signalium
217 144 molten.lumiium
220 144 molten.artherium-sn
223 144 molten.tanmolyium beta-c
226 144 molten.dalisenite
229 144 molten.hikarium
232 144 molten.tairitsu
235 144 molten.precious metals alloy
238 144 molten.enriched naquadah alloy
241 144 molten.metastable oganesson
243 144 molten.shirabon
248 144 molten.hafnium
253 144 molten.zirconium
257 144 molten.bartimaeusnek
260 144 molten.ruthenium
263 144 molten.rhodium
266 144 molten.rhodium-plated palladium
269 144 molten.ruridit
272 144 molten.high durability compound steel
275 144 molten.ademic steel
285 144 molten.aluminium
291 144 molten.silicon
295 144 molten.titanium
297 144 molten.chrome
300 144 molten.cobalt
305 144 molten.nickel
353 144 molten.copper
357 144 molten.zinc
359 144 molten.arsenic
362 144 molten.tin
366 144 molten.antimony
369 144 molten.lanthanum
209 144 molten.cerium
374 144 molten.praseodymium
377 144 molten.neodymium
381 144 molten.promethium
384 144 molten.samarium
388 144 molten.europium
391 144 molten.gadolinium
394 144 molten.terbium
397 144 molten.dysprosium
400 144 molten.holmium
403 144 molten.ytterbium
407 144 molten.lead
408 16 molten.tellurium
413 144 molten.castiron
417 144 molten.steel
422 144 molten.stainlesssteel
425 144 molten.pigiron
469 144 molten.blacksteel
472 144 molten.damascussteel
475 144 molten.shadowsteel
479 144 molten.meteoriciron
524 144 molten.meteoricsteel
527 144 molten.annealedcopper
530 144 molten.redsteel
533 144 molten.bluesteel
536 144 molten.sterlingsilver
539 144 molten.rosegold
542 144 molten.bismuthbronze
545 144 molten.electricalsteel
548 144 molten.energeticalloy
551 144 molten.conductiveiron
554 144 molten.vanadiumsteel
557 144 molten.pulsatingiron
560 144 molten.soularium
563 144 molten.redstonealloy
566 144 molten.ardite
569 144 molten.reinforced
573 144 molten.duralumin
576 144 molten.endsteel
579 144 molten.energeticsilver
582 144 molten.nickelzincferrite
586 144 molten.nickelaluminide
589 144 molten.galliumarsenide
592 144 molten.pentacadmiummagnesiumhexaoxid
595 144 molten.silicon
597 144 molten.scandium
600 144 molten.titanium
602 144 molten.vanadium
605 144 molten.yttrium
608 144 molten.niobium
611 144 molten.palladium
614 144 molten.erbium
617 144 molten.thulium
620 144 molten.lutetium
623 144 molten.tantalum
626 144 molten.tungsten
629 144 molten.osmium
632 144 molten.iridium
635 144 molten.neutronium
638 144 molten.superconductoruivbase
641 144 molten.superconductorumvbase
644 144 molten.magmatter
647 144 molten.shijima
650 144 molten.churitsu
653 144 molten.terrasteel
656 144 molten.elvenelementium
659 144 molten.nichrome
662 144 molten.kanthal
665 144 molten.tungstensteel
668 144 molten.osmiridium
671 144 molten.sunnarium
674 144 molten.adamantium
677 144 molten.electrumflux
680 144 molten.enderium
683 144 molten.naquadah
687 144 molten.naquadahalloy
689 144 molten.naquadahenriched
694 144 molten.naquadria
699 144 molten.tritanium
702 144 molten.mithril
704 144 molten.shadowiron
707 144 molten.ultimet
710 144 molten.blackbronze
713 144 molten.vanadiumgallium
716 144 molten.yttriumbariumcuprate
719 144 molten.niobiumnitride
722 144 molten.niobiumtitanium
725 144 molten.vibrantalloy
728 144 molten.shadow
731 144 molten.tungstencarbide
734 144 molten.hssg
737 144 molten.hsse
740 144 molten.hsss
743 144 molten.enderiumbase
746 144 molten.galgadorian
750 144 molten.enhancedgalgadorian
754 144 molten.manyullyn
757 144 molten.mytryl
760 144 molten.blackplutonium
763 144 molten.quantium
766 144 molten.oriharukon
769 144 molten.infinitycatalyst
772 144 molten.bedrockium
775 144 molten.infinity
778 144 molten.mysteriouscrystal
781 144 molten.crystallinealloy
784 144 molten.melodicalloy
787 144 molten.stellaralloy
790 144 molten.crystallinepinkslime
793 144 molten.vividalloy
796 144 molten.alduorite
799 144 molten.vulcanite
802 144 molten.tpvalloy
805 144 molten.transcendentmetal
809 144 molten.enrichedholmium
812 144 molten.deepiron
815 144 molten.siliconsolargrade
818 144 molten.trinium
821 144 molten.desh
824 144 molten.chrysotile
827 144 molten.vyroxeres
830 144 molten.ceruclase
833 144 molten.tartarite
836 144 molten.orichalcum
839 144 molten.superconductoruevbase
842 144 molten.draconium
844 144 molten.draconiumawakened
847 144 molten.ichorium
850 144 molten.cosmicneutronium
853 144 molten.longasssuperconductornameforuhvwire
856 144 molten.longasssuperconductornameforuvwire
859 144 molten.titaniumonabariumdecacoppereikosaoxid
862 144 molten.uraniumtriplatinid
865 144 molten.vanadiumtriindinid
868 144 molten.tetraindiumditindibariumtitaniumheptacoppertetrakaidekaoxid
871 144 molten.tetranaquadahdiindiumhexaplatiumosminid
399 144 molten.holmium
625 144 molten.tungsten
352 144 molten.copper
365 144 molten.antimony
887 144 molten.iron
348 144 molten.nickel
356 144 molten.zinc
358 144 molten.arsenic
411 144 molten.lead
908 36 molten.silicon
25 144 molten.glass
924 16 molten.platinum
926 16 molten.naquadah
968 144 molten.iron
1284 144 molten.abyssalalloy
1287 144 molten.arcanite
1290 144 molten.arceusalloy2b
1293 144 molten.astraltitanium
1296 144 molten.botmium
1299 144 molten.celestialtungsten
1301 144 molten.cinobitea243
1304 144 molten.dragonblood
1307 144 molten.energycrystal
1310 144 molten.grisium
1313 144 molten.hs188a
1316 144 molten.hastelloyc276
1319 144 molten.hastelloyn
1322 144 molten.hastelloyw
1325 144 molten.hastelloyx
1328 144 molten.helicopter
1331 144 molten.hypogen
1334 144 molten.incoloy020
1337 144 molten.incoloyds
1340 144 molten.incoloyma956
1343 144 molten.inconel625
1346 144 molten.inconel690
1349 144 molten.inconel792
1352 144 molten.lafiumcompound
1355 144 molten.laurenium
1358 144 molten.maragingsteel250
1361 144 molten.maragingsteel300
1364 144 molten.maragingsteel350
1367 144 molten.niobiumcarbide
1370 144 molten.nitinol60
1373 144 molten.octiron
1376 144 molten.pikyonium64b
1379 144 molten.quantum
1382 144 molten.staballoy
1385 144 molten.stellite
1388 144 molten.talonite
1391 144 molten.tantalloy60
1394 144 molten.tantalloy61
1397 144 molten.tantalumcarbide
1400 144 molten.titansteel
1403 144 molten.triniumnaquadahcarbonite
1406 144 molten.triniumtitaniumalloy
1409 144 molten.tungstentitaniumcarbide
1412 144 molten.watertightsteel
1415 144 molten.zeron100
]==]
local aliases=[==[
1417 850
1418 775
1419 653
1420 656
1421 187
1422 192
1423 194
1424 197
1425 200
1426 203
208 206
1427 210
1428 214
1429 217
1430 220
1431 223
1432 226
1433 229
1434 232
1435 235
1436 238
1437 241
1438 243
1439 248
1440 253
1441 257
1442 260
1443 263
1444 266
1445 269
1446 272
1447 275
291 595
1448 597
295 600
1449 602
1450 605
1451 608
1452 611
1453 614
1454 617
1455 620
1456 623
1457 626
1458 629
1459 632
1460 635
1461 638
1462 641
1463 644
1464 647
1465 650
1466 659
1467 662
1468 665
1469 668
1470 671
1471 674
1472 677
1473 680
935 683
1474 687
1475 689
1476 694
1477 699
1478 702
1479 704
1480 707
1481 710
1482 713
1483 716
1484 719
1485 722
1486 725
1487 728
1488 731
1489 734
1490 737
1491 740
1492 743
1493 746
1494 750
1495 754
1496 757
1497 760
1498 763
1499 766
1500 769
1501 772
1502 778
1503 781
1504 784
1505 787
1506 790
1507 793
1508 796
1509 799
1510 802
1511 805
1512 809
1513 812
1514 815
1515 818
1516 821
1517 824
1518 827
1519 830
1520 833
1521 836
1522 839
1523 842
1524 844
1525 847
1526 853
1527 856
1528 859
1529 862
1530 865
1531 868
1532 871
]==]
local recipes=[==[
1000:1,304:1|306:1,968:2
1000:1,308:1|306:1,968:2
1001:1,304:1|306:1,968:2
1001:1,308:1|306:1,968:2
1002:1,304:1|306:1,968:2
1002:1,308:1|306:1,968:2
1003:1,304:1|306:1,968:2
1003:1,308:1|306:1,968:2
1004:1,304:1|306:1,968:2
1004:1,308:1|306:1,968:2
1005:1,304:1|306:1,968:2
1005:1,308:1|306:1,968:2
1006:1,304:1|306:1,968:2
1006:1,308:1|306:1,968:2
1007:1,304:1|306:1,968:2
1007:1,308:1|306:1,968:2
1008:1,304:1|306:1,968:2
1008:1,308:1|306:1,968:2
1009:1,304:1|306:1,968:2
1009:1,308:1|306:1,968:2
100:4,13:0,39:3000|600:1,78:3000
1010:1,304:1|306:1,968:2
1010:1,308:1|306:1,968:2
1011:1,304:1|306:1,968:2
1011:1,308:1|306:1,968:2
1012:1,304:1|306:1,968:2
1012:1,308:1|306:1,968:2
1013:1,304:1|306:1,968:2
1013:1,308:1|306:1,968:2
1014:1,304:1|306:1,968:2
1014:1,308:1|306:1,968:2
1015:1,304:1|306:1,968:2
1015:1,308:1|306:1,968:2
1016:1,304:1|306:1,968:2
1016:1,308:1|306:1,968:2
1017:1,304:1|306:1,968:2
1017:1,308:1|306:1,968:2
1018:1,304:1|306:1,968:2
1018:1,308:1|306:1,968:2
1019:1,304:1|306:1,968:2
1019:1,308:1|306:1,968:2
1020:1,304:1|306:1,968:2
1020:1,308:1|306:1,968:2
1021:1,304:1|306:1,968:2
1021:1,308:1|306:1,968:2
1022:1,304:1|306:1,968:2
1022:1,308:1|306:1,968:2
1023:1,304:1|306:1,968:2
1023:1,308:1|306:1,968:2
1024:1,304:1|306:1,968:2
1024:1,308:1|306:1,968:2
1025:1,304:1|306:1,968:2
1025:1,308:1|306:1,968:2
1026:1,304:1|306:1,968:2
1026:1,308:1|306:1,968:2
1027:1,304:1|306:1,968:2
1027:1,308:1|306:1,968:2
1028:1,304:1|306:1,968:2
1028:1,308:1|306:1,968:2
1029:1,304:1|306:1,968:2
1029:1,308:1|306:1,968:2
102:4|103:1
1030:1,304:1|306:1,968:2
1030:1,308:1|306:1,968:2
1031:1,304:1|306:1,968:2
1031:1,308:1|306:1,968:2
1032:1,304:1|306:1,968:2
1032:1,308:1|306:1,968:2
1033:1,304:1|306:1,968:2
1033:1,308:1|306:1,968:2
1034:1,304:1|306:1,968:2
1034:1,308:1|306:1,968:2
1035:1,304:1|306:1,968:2
1035:1,308:1|306:1,968:2
1036:1,304:1|306:1,968:2
1036:1,308:1|306:1,968:2
1037:1,304:1|306:1,968:2
1037:1,308:1|306:1,968:2
1038:1,304:1|306:1,968:2
1038:1,308:1|306:1,968:2
1039:1,304:1|306:1,968:2
1039:1,308:1|306:1,968:2
1040:1,304:1|306:1,968:2
1040:1,308:1|306:1,968:2
1041:1,304:1|306:1,968:2
1041:1,308:1|306:1,968:2
1042:1,304:1|306:1,968:2
1042:1,308:1|306:1,968:2
1043:1,304:1|306:1,968:2
1043:1,308:1|306:1,968:2
1044:1,304:1|306:1,968:2
1044:1,308:1|306:1,968:2
1045:1,304:1|306:1,968:2
1045:1,308:1|306:1,968:2
1046:1,304:1|306:1,968:2
1046:1,308:1|306:1,968:2
1047:1,304:1|306:1,968:2
1047:1,308:1|306:1,968:2
1048:1,304:1|306:1,968:2
1048:1,308:1|306:1,968:2
1049:1,304:1|306:1,968:2
1049:1,308:1|306:1,968:2
1050:1,304:1|306:1,968:2
1050:1,308:1|306:1,968:2
1051:1,304:1|306:1,968:2
1051:1,308:1|306:1,968:2
1052:1,304:1|306:1,968:2
1052:1,308:1|306:1,968:2
1053:1,304:1|306:1,968:2
1053:1,308:1|306:1,968:2
1054:1,304:1|306:1,968:2
1054:1,308:1|306:1,968:2
1055:1,304:1|306:1,968:2
1055:1,308:1|306:1,968:2
1056:1,304:1|306:1,968:2
1056:1,308:1|306:1,968:2
1057:1,304:1|306:1,968:2
1057:1,308:1|306:1,968:2
1058:1,304:1|306:1,968:2
1058:1,308:1|306:1,968:2
1059:1,304:1|306:1,968:2
1059:1,308:1|306:1,968:2
1060:1,304:1|306:1,968:2
1060:1,308:1|306:1,968:2
1061:1,304:1|306:1,968:2
1061:1,308:1|306:1,968:2
1062:1,304:1|306:1,968:2
1062:1,308:1|306:1,968:2
1063:1,304:1|306:1,968:2
1063:1,308:1|306:1,968:2
1064:1,304:1|306:1,968:2
1064:1,308:1|306:1,968:2
1065:1,304:1|306:1,968:2
1065:1,308:1|306:1,968:2
1066:1,304:1|306:1,968:2
1066:1,308:1|306:1,968:2
1067:1,304:1|306:1,968:2
1067:1,308:1|306:1,968:2
1068:1,304:1|306:1,968:2
1068:1,308:1|306:1,968:2
1069:1,304:1|306:1,968:2
1069:1,308:1|306:1,968:2
1070:1,304:1|306:1,968:2
1070:1,308:1|306:1,968:2
1071:1,304:1|306:1,968:2
1071:1,308:1|306:1,968:2
1072:1,304:1|306:1,968:2
1072:1,308:1|306:1,968:2
1073:1,304:1|306:1,968:2
1073:1,308:1|306:1,968:2
1074:1,304:1|306:1,968:2
1074:1,308:1|306:1,968:2
1075:1,304:1|306:1,968:2
1075:1,308:1|306:1,968:2
1076:1,304:1|306:1,968:2
1076:1,308:1|306:1,968:2
1077:1,304:1|306:1,968:2
1077:1,308:1|306:1,968:2
1078:1,304:1|306:1,968:2
1078:1,308:1|306:1,968:2
1079:1,304:1|306:1,968:2
1079:1,308:1|306:1,968:2
1080:1,304:1|306:1,968:2
1080:1,308:1|306:1,968:2
1081:1,304:1|306:1,968:2
1081:1,308:1|306:1,968:2
1082:1,304:1|306:1,968:2
1082:1,308:1|306:1,968:2
1083:1,304:1|306:1,968:2
1083:1,308:1|306:1,968:2
1084:1,304:1|306:1,968:2
1084:1,308:1|306:1,968:2
1085:1,304:1|306:1,968:2
1085:1,308:1|306:1,968:2
1086:1,304:1|306:1,968:2
1086:1,308:1|306:1,968:2
1087:1,304:1|306:1,968:2
1087:1,308:1|306:1,968:2
1088:1,304:1|306:1,968:2
1088:1,308:1|306:1,968:2
1089:1,304:1|306:1,968:2
1089:1,308:1|306:1,968:2
1090:1,304:1|306:1,968:2
1090:1,308:1|306:1,968:2
1091:1,304:1|306:1,968:2
1091:1,308:1|306:1,968:2
1092:1,304:1|306:1,968:2
1092:1,308:1|306:1,968:2
1093:1,304:1|306:1,968:2
1093:1,308:1|306:1,968:2
1094:1,304:1|306:1,968:2
1094:1,308:1|306:1,968:2
1095:1,304:1|306:1,968:2
1095:1,308:1|306:1,968:2
1096:1,304:1|306:1,968:2
1096:1,308:1|306:1,968:2
1097:1,304:1|306:1,968:2
1097:1,308:1|306:1,968:2
1098:1,304:1|306:1,968:2
1098:1,308:1|306:1,968:2
1099:1,304:1|306:1,968:2
1099:1,308:1|306:1,968:2
1100:1,304:1|306:1,968:2
1100:1,308:1|306:1,968:2
1101:1,304:1|306:1,968:2
1101:1,308:1|306:1,968:2
1102:1,304:1|306:1,968:2
1102:1,308:1|306:1,968:2
1103:1,304:1|306:1,968:2
1103:1,308:1|306:1,968:2
1104:1,304:1|306:1,968:2
1104:1,308:1|306:1,968:2
1105:1,304:1|306:1,968:2
1105:1,308:1|306:1,968:2
1106:1,304:1|306:1,968:2
1106:1,308:1|306:1,968:2
1107:1,304:1|306:1,968:2
1107:1,308:1|306:1,968:2
1108:1,304:1|306:1,968:2
1108:1,308:1|306:1,968:2
1109:1,304:1|306:1,968:2
1109:1,308:1|306:1,968:2
1110:1,304:1|306:1,968:2
1110:1,308:1|306:1,968:2
1111:1,304:1|306:1,968:2
1111:1,308:1|306:1,968:2
1112:1,304:1|306:1,968:2
1112:1,308:1|306:1,968:2
1113:1,304:1|306:1,968:2
1113:1,308:1|306:1,968:2
1114:1,304:1|306:1,968:2
1114:1,308:1|306:1,968:2
1115:1,304:1|306:1,968:2
1115:1,308:1|306:1,968:2
1116:1,304:1|306:1,968:2
1116:1,308:1|306:1,968:2
1117:1,304:1|306:1,968:2
1117:1,308:1|306:1,968:2
1118:1,304:1|306:1,968:2
1118:1,308:1|306:1,968:2
1119:1,304:1|306:1,968:2
1119:1,308:1|306:1,968:2
1120:1,304:1|306:1,968:2
1120:1,308:1|306:1,968:2
1121:1,304:1|306:1,968:2
1121:1,308:1|306:1,968:2
1122:1,304:1|306:1,968:2
1122:1,308:1|306:1,968:2
1123:1,304:1|306:1,968:2
1123:1,308:1|306:1,968:2
1124:1,304:1|306:1,968:2
1124:1,308:1|306:1,968:2
1125:1,304:1|306:1,968:2
1125:1,308:1|306:1,968:2
1126:1,304:1|306:1,968:2
1126:1,308:1|306:1,968:2
1127:1,304:1|306:1,968:2
1127:1,308:1|306:1,968:2
1128:1,304:1|306:1,968:2
1128:1,308:1|306:1,968:2
1129:1,304:1|306:1,968:2
1129:1,308:1|306:1,968:2
112:1,1208:2|289:1000,292:1,968:3
112:1,1209:2|289:1000,292:1,968:3
112:1,1210:2|289:1000,292:1,968:3
112:1,1211:2|289:1000,292:1,968:3
112:1,1212:2|289:1000,292:1,968:3
112:1,1213:2|289:1000,292:1,968:3
112:1,302:2|289:1000,300:3,292:1
112:1,348:2|289:1000,305:3,292:1
112:1,349:2|289:1000,305:3,292:1
112:1,352:2|289:1000,353:3,292:1
112:1,355:2|289:3000,353:3,292:1
112:1,356:2|289:1000,357:3,292:1
112:1,358:2|289:1000,359:3,292:1
112:1,361:2|289:1000,362:3,292:1
112:1,364:2|289:1000,362:3,292:1
112:1,365:2|289:1000,366:3,292:1
112:1,411:2|289:1000,407:3,292:1
112:1,412:5|36:1000,413:1,414:3
112:1,477:4|475:4
112:1,887:2|289:1000,292:1,968:3
112:2,290:3|36:2000,291:1,292:1
112:3,38:10|289:3000,285:4
1130:1,304:1|306:1,968:2
1130:1,308:1|306:1,968:2
1131:1,304:1|306:1,968:2
1131:1,308:1|306:1,968:2
1132:1,304:1|306:1,968:2
1132:1,308:1|306:1,968:2
1133:1,304:1|306:1,968:2
1133:1,308:1|306:1,968:2
1134:1,304:1|306:1,968:2
1134:1,308:1|306:1,968:2
1135:1,304:1|306:1,968:2
1135:1,308:1|306:1,968:2
1136:1,304:1|306:1,968:2
1136:1,308:1|306:1,968:2
1137:1,304:1|306:1,968:2
1137:1,308:1|306:1,968:2
1138:1,304:1|306:1,968:2
1138:1,308:1|306:1,968:2
1139:1,304:1|306:1,968:2
1139:1,308:1|306:1,968:2
1140:1,304:1|306:1,968:2
1140:1,308:1|306:1,968:2
1141:1,304:1|306:1,968:2
1141:1,308:1|306:1,968:2
1142:1,304:1|306:1,968:2
1142:1,308:1|306:1,968:2
1143:1,304:1|306:1,968:2
1143:1,308:1|306:1,968:2
1144:1,304:1|306:1,968:2
1144:1,308:1|306:1,968:2
1145:1,304:1|306:1,968:2
1145:1,308:1|306:1,968:2
1146:1,304:1|306:1,968:2
1146:1,308:1|306:1,968:2
1147:1,304:1|306:1,968:2
1147:1,308:1|306:1,968:2
1148:1,304:1|306:1,968:2
1148:1,308:1|306:1,968:2
1149:1,304:1|306:1,968:2
1149:1,308:1|306:1,968:2
1150:1,304:1|306:1,968:2
1150:1,308:1|306:1,968:2
1151:1,304:1|306:1,968:2
1151:1,308:1|306:1,968:2
1152:1,304:1|306:1,968:2
1152:1,308:1|306:1,968:2
1153:1,304:1|306:1,968:2
1153:1,308:1|306:1,968:2
1154:1,304:1|306:1,968:2
1154:1,308:1|306:1,968:2
1155:1,304:1|306:1,968:2
1155:1,308:1|306:1,968:2
1156:1,304:1|306:1,968:2
1156:1,308:1|306:1,968:2
1157:1,304:1|306:1,968:2
1157:1,308:1|306:1,968:2
1158:1,304:1|306:1,968:2
1158:1,308:1|306:1,968:2
1159:1,304:1|306:1,968:2
1159:1,308:1|306:1,968:2
1160:1,304:1|306:1,968:2
1160:1,308:1|306:1,968:2
1161:1,304:1|306:1,968:2
1161:1,308:1|306:1,968:2
1162:1,304:1|306:1,968:2
1162:1,308:1|306:1,968:2
1163:1,304:1|306:1,968:2
1163:1,308:1|306:1,968:2
1164:1,304:1|306:1,968:2
1164:1,308:1|306:1,968:2
1165:1,304:1|306:1,968:2
1165:1,308:1|306:1,968:2
1166:1,304:1|306:1,968:2
1166:1,308:1|306:1,968:2
1167:1,304:1|306:1,968:2
1167:1,308:1|306:1,968:2
1168:1,304:1|306:1,968:2
1168:1,308:1|306:1,968:2
1169:1,304:1|306:1,968:2
1169:1,308:1|306:1,968:2
1170:1,304:1|306:1,968:2
1170:1,308:1|306:1,968:2
1171:1,304:1|306:1,968:2
1171:1,308:1|306:1,968:2
1172:1,304:1|306:1,968:2
1172:1,308:1|306:1,968:2
1173:1,304:1|306:1,968:2
1173:1,308:1|306:1,968:2
1174:1,304:1|306:1,968:2
1174:1,308:1|306:1,968:2
1175:1,304:1|306:1,968:2
1175:1,308:1|306:1,968:2
1176:1,304:1|306:1,968:2
1176:1,308:1|306:1,968:2
1177:1,304:1|306:1,968:2
1177:1,308:1|306:1,968:2
1178:1,304:1|306:1,968:2
1178:1,308:1|306:1,968:2
1179:1,304:1|306:1,968:2
1179:1,308:1|306:1,968:2
1180:1,304:1|306:1,968:2
1180:1,308:1|306:1,968:2
1181:1,304:1|306:1,968:2
1181:1,308:1|306:1,968:2
1182:1,304:1|306:1,968:2
1182:1,308:1|306:1,968:2
1183:1,304:1|306:1,968:2
1183:1,308:1|306:1,968:2
1184:1,304:1|306:1,968:2
1184:1,308:1|306:1,968:2
1185:1,304:1|306:1,968:2
1185:1,308:1|306:1,968:2
1186:1,304:1|306:1,968:2
1186:1,308:1|306:1,968:2
1187:1,304:1|306:1,968:2
1187:1,308:1|306:1,968:2
1188:1,304:1|306:1,968:2
1188:1,308:1|306:1,968:2
1189:1,304:1|306:1,968:2
1189:1,308:1|306:1,968:2
1190:1,304:1|306:1,968:2
1190:1,308:1|306:1,968:2
1191:1,304:1|306:1,968:2
1191:1,308:1|306:1,968:2
1192:1,304:1|306:1,968:2
1192:1,308:1|306:1,968:2
1193:1,304:1|306:1,968:2
1193:1,308:1|306:1,968:2
1194:1,304:1|306:1,968:2
1194:1,308:1|306:1,968:2
1195:1,304:1|306:1,968:2
1195:1,308:1|306:1,968:2
1196:1,304:1|306:1,968:2
1196:1,308:1|306:1,968:2
1197:1,304:1|306:1,968:2
1197:1,308:1|306:1,968:2
1198:1,304:1|306:1,968:2
1198:1,308:1|306:1,968:2
1199:1,304:1|306:1,968:2
1199:1,308:1|306:1,968:2
1200:1,304:1|306:1,968:2
1200:1,308:1|306:1,968:2
1201:1,304:1|306:1,968:2
1201:1,308:1|306:1,968:2
1214:1,304:1|306:1,968:3
1214:1,308:1|306:1,968:3
1215:1,304:1|306:1,968:3
1215:1,308:1|306:1,968:3
1216:1,304:1|306:1,968:3
1216:1,308:1|306:1,968:3
1217:1,304:1|306:1,968:3
1217:1,308:1|306:1,968:3
1218:1,304:1|306:1,968:3
1218:1,308:1|306:1,968:3
1219:1,304:1|306:1,968:3
1219:1,308:1|306:1,968:3
1220:1,304:1|306:1,968:3
1220:1,308:1|306:1,968:3
1221:1,304:1|306:1,968:3
1221:1,308:1|306:1,968:3
1222:1,304:1|306:1,968:3
1222:1,308:1|306:1,968:3
1223:1,304:1|306:1,968:3
1223:1,308:1|306:1,968:3
1224:1,304:1|306:1,968:3
1224:1,308:1|306:1,968:3
1225:1,304:1|306:1,968:3
1225:1,308:1|306:1,968:3
1226:1,304:1|306:1,968:3
1226:1,308:1|306:1,968:3
1227:1,304:1|306:1,968:3
1227:1,308:1|306:1,968:3
1228:1,304:1|306:1,968:3
1228:1,308:1|306:1,968:3
1229:1,304:1|306:1,968:3
1229:1,308:1|306:1,968:3
1230:1,304:1|306:1,968:3
1230:1,308:1|306:1,968:3
1231:1,304:1|306:1,968:3
1231:1,308:1|306:1,968:3
1232:1,304:1|306:1,968:3
1232:1,308:1|306:1,968:3
1233:1,304:1|306:1,968:3
1233:1,308:1|306:1,968:3
1234:1,304:1|306:1,968:3
1234:1,308:1|306:1,968:3
1235:1,304:1|306:1,968:3
1235:1,308:1|306:1,968:3
1236:1,304:1|306:1,968:3
1236:1,308:1|306:1,968:3
1237:1,304:1|306:1,968:3
1237:1,308:1|306:1,968:3
1238:1,304:1|306:1,968:3
1238:1,308:1|306:1,968:3
1239:1,304:1|306:1,968:3
1239:1,308:1|306:1,968:3
1240:1,304:1|306:1,968:3
1240:1,308:1|306:1,968:3
1241:1,304:1|306:1,968:3
1241:1,308:1|306:1,968:3
1242:1,304:1|306:1,968:3
1242:1,308:1|306:1,968:3
1243:1,304:1|306:1,968:3
1243:1,308:1|306:1,968:3
1244:1,304:1|306:1,968:3
1244:1,308:1|306:1,968:3
1245:1,304:1|306:1,968:3
1245:1,308:1|306:1,968:3
1246:1,304:1|306:1,968:3
1246:1,308:1|306:1,968:3
1247:1,304:1|306:1,968:3
1247:1,308:1|306:1,968:3
1248:1,304:1|306:1,968:3
1248:1,308:1|306:1,968:3
1249:1,304:1|306:1,968:3
1249:1,308:1|306:1,968:3
1250:1,304:1|306:1,968:3
1250:1,308:1|306:1,968:3
1251:1,304:1|306:1,968:3
1251:1,308:1|306:1,968:3
1252:1,304:1|306:1,968:3
1252:1,308:1|306:1,968:3
1253:1,304:1|306:1,968:3
1253:1,308:1|306:1,968:3
1254:1,304:1|306:1,968:3
1254:1,308:1|306:1,968:3
1255:1,304:1|306:1,968:3
1255:1,308:1|306:1,968:3
1256:1,304:1|306:1,968:3
1256:1,308:1|306:1,968:3
1257:1,304:1|306:1,968:3
1257:1,308:1|306:1,968:3
1258:1,304:1|306:1,968:3
1258:1,308:1|306:1,968:3
1259:1,304:1|306:1,968:3
1259:1,308:1|306:1,968:3
1260:1,304:1|306:1,968:3
1260:1,308:1|306:1,968:3
1261:1,304:1|306:1,968:3
1261:1,308:1|306:1,968:3
1264:1,304:2|306:1,968:4
1264:1,308:2|306:1,968:4
1265:1,304:2|306:1,968:4
1265:1,308:2|306:1,968:4
1266:1,304:2|306:1,968:4
1266:1,308:2|306:1,968:4
1267:1,304:2|306:1,968:4
1267:1,308:2|306:1,968:4
1268:1,304:2|306:1,968:4
1268:1,308:2|306:1,968:4
1269:1,304:2|306:1,968:4
1269:1,308:2|306:1,968:4
1270:1,304:2|306:1,968:4
1270:1,308:2|306:1,968:4
1271:1,304:2|306:1,968:4
1271:1,308:2|306:1,968:4
1272:1,304:2|306:1,968:4
1272:1,308:2|306:1,968:4
1273:1,304:2|306:1,968:4
1273:1,308:2|306:1,968:4
1274:1,304:2|306:1,968:4
1274:1,308:2|306:1,968:4
1275:1,304:2|306:1,968:4
1275:1,308:2|306:1,968:4
1276:1,304:2|306:1,968:6
1276:1,308:2|306:1,968:6
1277:1,304:2|306:1,968:6
1277:1,308:2|306:1,968:6
1283:1|1284:1
1286:1|1287:1
1289:1|1290:1
1292:1|1293:1
1295:1|1296:1
1298:1|1299:1
1300:1|1301:1
1303:1|1304:1
1306:1|1307:1
1309:1|1310:1
1312:1|1313:1
1315:1|1316:1
1318:1|1319:1
1321:1|1322:1
1324:1|1325:1
1327:1|1328:1
1330:1|1331:1
1333:1|1334:1
1336:1|1337:1
1339:1|1340:1
133:4,1:0,39:6000|625:1,155:3000
133:8,112:3|289:3000,626:2
1342:1|1343:1
1345:1|1346:1
1348:1|1349:1
134:425,906:0,907:2|908:1,909:1
134:850,193:1,27:0|194:1
134:850,196:1,27:0|197:1
134:850,199:1,27:0|200:1
134:850,202:1,27:0|203:1
134:850,205:1,27:0|206:1
134:850,213:1,27:0|214:1
134:850,216:1,27:0|217:1
134:850,219:1,27:0|220:1
134:850,222:1,27:0|223:1
134:850,225:1,27:0|226:1
134:850,228:1,27:0|229:1
134:850,231:1,27:0|232:1
134:850,234:1,27:0|235:1
134:850,237:1,27:0|238:1
134:850,240:1,27:0|241:1
134:850,265:1,27:0|266:1
134:850,268:1,27:0|269:1
134:850,271:1,27:0|272:1
134:850,274:1,27:0|275:1
134:850,27:0,287:1|285:1
134:850,27:0,299:1|300:1
134:850,27:0,477:1|704:1
134:850,27:0,559:1|560:1
134:850,27:0,575:1|576:1
134:850,27:0,591:1|592:1
134:850,27:0,599:1|600:1
134:850,27:0,622:1|623:1
134:850,27:0,625:1|626:1
134:850,27:0,628:1|629:1
134:850,27:0,631:1|632:1
134:850,27:0,637:1|638:1
134:850,27:0,640:1|641:1
134:850,27:0,646:1|647:1
134:850,27:0,649:1|650:1
134:850,27:0,658:1|659:1
134:850,27:0,664:1|665:1
134:850,27:0,667:1|668:1
134:850,27:0,670:1|671:1
134:850,27:0,676:1|677:1
134:850,27:0,679:1|680:1
134:850,27:0,682:1|683:1
134:850,27:0,686:1|687:1
134:850,27:0,698:1|699:1
134:850,27:0,701:1|702:1
134:850,27:0,712:1|713:1
134:850,27:0,721:1|722:1
134:850,27:0,730:1|731:1
134:850,27:0,733:1|734:1
134:850,27:0,736:1|737:1
134:850,27:0,739:1|740:1
134:850,27:0,742:1|743:1
134:850,27:0,759:1|760:1
134:850,27:0,762:1|763:1
134:850,27:0,765:1|766:1
134:850,27:0,768:1|769:1
134:850,27:0,771:1|772:1
134:850,27:0,774:1|775:1
134:850,27:0,777:1|778:1
134:850,27:0,780:1|781:1
134:850,27:0,783:1|784:1
134:850,27:0,786:1|787:1
134:850,27:0,789:1|790:1
134:850,27:0,795:1|796:1
134:850,27:0,798:1|799:1
134:850,27:0,801:1|802:1
134:850,27:0,811:1|812:1
134:850,27:0,814:1|815:1
134:850,27:0,817:1|818:1
134:850,27:0,823:1|824:1
134:850,27:0,826:1|827:1
134:850,27:0,829:1|830:1
134:850,27:0,832:1|833:1
134:850,27:0,835:1|836:1
134:850,27:0,838:1|839:1
134:850,27:0,843:1|844:1
134:850,27:0,849:1|850:1
134:850,27:0,852:1|853:1
134:850,27:0,855:1|856:1
134:850,27:0,858:1|859:1
134:850,27:0,861:1|862:1
134:850,27:0,864:1|865:1
134:850,27:0,867:1|868:1
134:850,27:0,870:1|871:1
134:850,27:0,93:1|694:1
134:850,27:0,97:1|689:1
134:850,634:1,27:0|635:1
134:850,7:1,27:0|243:1
134:850,99:2,1:0|926:1
1351:1|1352:1
1354:1|1355:1
1357:1|1358:1
1360:1|1361:1
1363:1|1364:1
1366:1|1367:1
1369:1|1370:1
1372:1|1373:1
1375:1|1376:1
1378:1|1379:1
1381:1|1382:1
1384:1|1385:1
1387:1|1388:1
1390:1|1391:1
1393:1|1394:1
1396:1|1397:1
1399:1|1400:1
13:0,14:1|15:1
13:0,170:1|184:1
13:0,176:1|297:1
13:0,287:1|285:1
13:0,28:1|30:1
13:0,299:1|300:1
13:0,368:1|369:1
13:0,371:1|209:1
13:0,373:1|374:1
13:0,376:1|377:1
13:0,379:1|377:1
13:0,380:1|381:1
13:0,383:1|384:1
13:0,386:1|384:1
13:0,387:1|388:1
13:0,390:1|391:1
13:0,393:1|394:1
13:0,396:1|397:1
13:0,399:1|400:1
13:0,402:1|403:1
13:0,416:1|417:1
13:0,419:1|417:1
13:0,421:1|422:1
13:0,468:1|469:1
13:0,471:1|472:1
13:0,474:1|475:1
13:0,477:1|704:1
13:0,478:1|479:1
13:0,526:1|524:1
13:0,529:1|530:1
13:0,532:1|533:1
13:0,535:1|536:1
13:0,538:1|539:1
13:0,541:1|542:1
13:0,544:1|545:1
13:0,547:1|548:1
13:0,550:1|551:1
13:0,553:1|554:1
13:0,556:1|557:1
13:0,559:1|560:1
13:0,562:1|563:1
13:0,565:1|566:1
13:0,571:1|569:1
13:0,572:1|573:1
13:0,575:1|576:1
13:0,578:1|579:1
13:0,584:1|582:1
13:0,588:1|589:1
13:0,591:1|592:1
13:0,594:1|595:1
13:0,596:1|597:1
13:0,599:1|600:1
13:0,604:1|605:1
13:0,607:1|608:1
13:0,610:1|611:1
13:0,613:1|614:1
13:0,616:1|617:1
13:0,619:1|620:1
13:0,622:1|623:1
13:0,625:1|626:1
13:0,628:1|629:1
13:0,631:1|632:1
13:0,637:1|638:1
13:0,640:1|641:1
13:0,643:1|644:1
13:0,646:1|647:1
13:0,649:1|650:1
13:0,652:1|653:1
13:0,655:1|656:1
13:0,658:1|659:1
13:0,661:1|662:1
13:0,664:1|665:1
13:0,670:1|671:1
13:0,673:1|674:1
13:0,679:1|680:1
13:0,698:1|699:1
13:0,69:1|70:1
13:0,701:1|702:1
13:0,706:1|707:1
13:0,709:1|710:1
13:0,712:1|713:1
13:0,715:1|716:1
13:0,718:1|719:1
13:0,721:1|722:1
13:0,724:1|725:1
13:0,727:1|728:1
13:0,730:1|731:1
13:0,733:1|734:1
13:0,736:1|737:1
13:0,739:1|740:1
13:0,742:1|743:1
13:0,748:1|746:1
13:0,753:1|754:1
13:0,756:1|757:1
13:0,759:1|760:1
13:0,762:1|763:1
13:0,765:1|766:1
13:0,768:1|769:1
13:0,771:1|772:1
13:0,774:1|775:1
13:0,777:1|778:1
13:0,780:1|781:1
13:0,783:1|784:1
13:0,786:1|787:1
13:0,789:1|790:1
13:0,792:1|793:1
13:0,795:1|796:1
13:0,798:1|799:1
13:0,801:1|802:1
13:0,804:1,627:144|805:1,806:72
13:0,808:1|809:1
13:0,811:1|812:1
13:0,814:1|815:1
13:0,820:1|821:1
13:0,823:1|824:1
13:0,826:1|827:1
13:0,829:1|830:1
13:0,832:1|833:1
13:0,835:1|836:1
13:0,838:1|839:1
13:0,846:1|847:1
13:0,852:1|853:1
13:0,855:1|856:1
13:0,858:1|859:1
13:0,861:1|862:1
13:0,864:1|865:1
13:0,867:1|868:1
13:0,870:1|871:1
13:0,89:1|602:1
1402:1|1403:1
1405:1|1406:1
1408:1|1409:1
1411:1|1412:1
1414:1|1415:1
146:3,13:0|924:2
166:1,13:0|253:1
169:3,170:3,171:1000|172:6,135:1,173:3000
181:1,13:0|182:1
186:1,13:0|187:1
189:4,190:2,191:144|187:1
193:1,27:0,138:1000|194:1
193:1,27:0,139:400|194:1
193:1,27:0,140:550|194:1
193:1,27:0,141:1000|194:1
193:1,27:0,142:100|194:1
193:1,27:0,143:700|194:1
193:1,27:0,144:250|194:1
196:1,27:0,138:1000|197:1
196:1,27:0,139:400|197:1
196:1,27:0,140:550|197:1
196:1,27:0,141:1000|197:1
196:1,27:0,142:100|197:1
196:1,27:0,143:700|197:1
196:1,27:0,144:250|197:1
199:1,27:0,138:1000|200:1
199:1,27:0,139:400|200:1
199:1,27:0,140:550|200:1
199:1,27:0,141:1000|200:1
199:1,27:0,142:100|200:1
199:1,27:0,143:700|200:1
199:1,27:0,144:250|200:1
1:0,105:2,255:1000|253:1,108:6
1:0,56:50,33:1|417:50,292:1
202:1,27:0,138:1000|203:1
202:1,27:0,139:400|203:1
202:1,27:0,140:550|203:1
202:1,27:0,141:1000|203:1
202:1,27:0,142:100|203:1
202:1,27:0,143:700|203:1
202:1,27:0,144:250|203:1
205:1,27:0,138:1000|206:1
205:1,27:0,139:400|206:1
205:1,27:0,140:550|206:1
205:1,27:0,141:1000|206:1
205:1,27:0,142:100|206:1
205:1,27:0,143:700|206:1
205:1,27:0,144:250|206:1
208:18,209:1,104:144|210:19
212:1,13:0|210:1
213:1,27:0,138:1000|214:1
213:1,27:0,139:400|214:1
213:1,27:0,140:550|214:1
213:1,27:0,141:1000|214:1
213:1,27:0,142:100|214:1
213:1,27:0,143:700|214:1
213:1,27:0,144:250|214:1
216:1,27:0,138:1000|217:1
216:1,27:0,139:400|217:1
216:1,27:0,140:550|217:1
216:1,27:0,141:1000|217:1
216:1,27:0,142:100|217:1
216:1,27:0,143:700|217:1
216:1,27:0,144:250|217:1
219:1,27:0,138:1000|220:1
219:1,27:0,139:400|220:1
219:1,27:0,140:550|220:1
219:1,27:0,141:1000|220:1
219:1,27:0,142:100|220:1
219:1,27:0,143:700|220:1
219:1,27:0,144:250|220:1
21:3,880:1,29:3000|352:1,881:5,882:2000
222:1,27:0,138:1000|223:1
222:1,27:0,139:400|223:1
222:1,27:0,140:550|223:1
222:1,27:0,141:1000|223:1
222:1,27:0,142:100|223:1
222:1,27:0,143:700|223:1
222:1,27:0,144:250|223:1
225:1,27:0,138:1000|226:1
225:1,27:0,139:400|226:1
225:1,27:0,140:550|226:1
225:1,27:0,141:1000|226:1
225:1,27:0,142:100|226:1
225:1,27:0,143:700|226:1
225:1,27:0,144:250|226:1
228:1,27:0,138:1000|229:1
228:1,27:0,139:400|229:1
228:1,27:0,140:550|229:1
228:1,27:0,141:1000|229:1
228:1,27:0,142:100|229:1
228:1,27:0,143:700|229:1
228:1,27:0,144:250|229:1
231:1,27:0,138:1000|232:1
231:1,27:0,139:400|232:1
231:1,27:0,140:550|232:1
231:1,27:0,141:1000|232:1
231:1,27:0,142:100|232:1
231:1,27:0,143:700|232:1
231:1,27:0,144:250|232:1
234:1,27:0,138:1000|235:1
234:1,27:0,139:400|235:1
234:1,27:0,140:550|235:1
234:1,27:0,141:1000|235:1
234:1,27:0,142:100|235:1
234:1,27:0,143:700|235:1
234:1,27:0,144:250|235:1
237:1,27:0,138:1000|238:1
237:1,27:0,139:400|238:1
237:1,27:0,140:550|238:1
237:1,27:0,141:1000|238:1
237:1,27:0,142:100|238:1
237:1,27:0,143:700|238:1
237:1,27:0,144:250|238:1
240:1,27:0,138:1000|241:1
240:1,27:0,139:400|241:1
240:1,27:0,140:550|241:1
240:1,27:0,141:1000|241:1
240:1,27:0,142:100|241:1
240:1,27:0,143:700|241:1
240:1,27:0,144:250|241:1
245:45,251:0|252:1,248:9,249:36000
245:5,246:0|247:1,248:1,249:4000
246:0,105:2,601:1000|600:1,108:6
24:6,880:1,29:3000|352:1,881:5,882:2000
256:1,13:0|257:1
259:1,13:0|260:1
262:1,13:0|263:1
265:1,27:0,138:1000|266:1
265:1,27:0,139:400|266:1
265:1,27:0,140:550|266:1
265:1,27:0,141:1000|266:1
265:1,27:0,142:100|266:1
265:1,27:0,143:700|266:1
265:1,27:0,144:250|266:1
268:1,27:0,138:1000|269:1
268:1,27:0,139:400|269:1
268:1,27:0,140:550|269:1
268:1,27:0,141:1000|269:1
268:1,27:0,142:100|269:1
268:1,27:0,143:700|269:1
268:1,27:0,144:250|269:1
26:3,880:1,29:3000|352:1,881:5,882:2000
271:1,27:0,138:1000|272:1
271:1,27:0,139:400|272:1
271:1,27:0,140:550|272:1
271:1,27:0,141:1000|272:1
271:1,27:0,142:100|272:1
271:1,27:0,143:700|272:1
271:1,27:0,144:250|272:1
274:1,27:0,138:1000|275:1
274:1,27:0,139:400|275:1
274:1,27:0,140:550|275:1
274:1,27:0,141:1000|275:1
274:1,27:0,142:100|275:1
274:1,27:0,143:700|275:1
274:1,27:0,144:250|275:1
27:0,177:1,29:1000|527:1
27:0,287:1,138:1000|285:1
27:0,287:1,139:400|285:1
27:0,287:1,140:550|285:1
27:0,287:1,141:1000|285:1
27:0,287:1,142:100|285:1
27:0,287:1,143:700|285:1
27:0,287:1,144:250|285:1
27:0,28:1,29:1000|30:1
27:0,299:1,138:1000|300:1
27:0,299:1,139:400|300:1
27:0,299:1,140:550|300:1
27:0,299:1,141:1000|300:1
27:0,299:1,142:100|300:1
27:0,299:1,143:700|300:1
27:0,299:1,144:250|300:1
27:0,420:1,29:1000|417:1,292:1
27:0,421:1,29:1000|422:1
27:0,468:1,29:1000|469:1
27:0,471:1,29:1000|472:1
27:0,477:1,138:1000|704:1
27:0,477:1,139:400|704:1
27:0,477:1,140:550|704:1
27:0,477:1,141:1000|704:1
27:0,477:1,142:100|704:1
27:0,477:1,143:700|704:1
27:0,477:1,144:250|704:1
27:0,478:1,29:1000|524:1
27:0,529:1,29:1000|530:1
27:0,532:1,29:1000|533:1
27:0,544:1,29:1000|545:1
27:0,547:1,39:1000|548:1
27:0,550:1,29:1000|551:1
27:0,553:1,29:1000|554:1
27:0,556:1,29:1000|557:1
27:0,559:1,138:1000|560:1
27:0,559:1,139:400|560:1
27:0,559:1,140:550|560:1
27:0,559:1,141:1000|560:1
27:0,559:1,142:100|560:1
27:0,559:1,143:700|560:1
27:0,559:1,144:250|560:1
27:0,562:1,29:1000|563:1
27:0,565:1,39:1000|566:1
27:0,56:1,33:1,29:1000|289:250,417:1,292:1
27:0,571:1,29:1000|569:1
27:0,575:1,138:1000|576:1
27:0,575:1,139:400|576:1
27:0,575:1,140:550|576:1
27:0,575:1,141:1000|576:1
27:0,575:1,142:100|576:1
27:0,575:1,143:700|576:1
27:0,575:1,144:250|576:1
27:0,578:1,39:1000|579:1
27:0,588:1,29:1000|589:1
27:0,591:1,138:1000|592:1
27:0,591:1,139:400|592:1
27:0,591:1,140:550|592:1
27:0,591:1,141:1000|592:1
27:0,591:1,142:100|592:1
27:0,591:1,143:700|592:1
27:0,591:1,144:250|592:1
27:0,599:1,138:1000|600:1
27:0,599:1,139:400|600:1
27:0,599:1,140:550|600:1
27:0,599:1,141:1000|600:1
27:0,599:1,142:100|600:1
27:0,599:1,143:700|600:1
27:0,599:1,144:250|600:1
27:0,622:1,138:1000|623:1
27:0,622:1,139:400|623:1
27:0,622:1,140:550|623:1
27:0,622:1,141:1000|623:1
27:0,622:1,142:100|623:1
27:0,622:1,143:700|623:1
27:0,622:1,144:250|623:1
27:0,625:1,138:1000|626:1
27:0,625:1,139:400|626:1
27:0,625:1,140:550|626:1
27:0,625:1,141:1000|626:1
27:0,625:1,142:100|626:1
27:0,625:1,143:700|626:1
27:0,625:1,144:250|626:1
27:0,628:1,138:1000|629:1
27:0,628:1,139:400|629:1
27:0,628:1,140:550|629:1
27:0,628:1,141:1000|629:1
27:0,628:1,142:100|629:1
27:0,628:1,143:700|629:1
27:0,628:1,144:250|629:1
27:0,631:1,138:1000|632:1
27:0,631:1,139:400|632:1
27:0,631:1,140:550|632:1
27:0,631:1,141:1000|632:1
27:0,631:1,142:100|632:1
27:0,631:1,143:700|632:1
27:0,631:1,144:250|632:1
27:0,637:1,138:1000|638:1
27:0,637:1,139:400|638:1
27:0,637:1,140:550|638:1
27:0,637:1,141:1000|638:1
27:0,637:1,142:100|638:1
27:0,637:1,143:700|638:1
27:0,637:1,144:250|638:1
27:0,640:1,138:1000|641:1
27:0,640:1,139:400|641:1
27:0,640:1,140:550|641:1
27:0,640:1,141:1000|641:1
27:0,640:1,142:100|641:1
27:0,640:1,143:700|641:1
27:0,640:1,144:250|641:1
27:0,646:1,138:1000|647:1
27:0,646:1,139:400|647:1
27:0,646:1,140:550|647:1
27:0,646:1,141:1000|647:1
27:0,646:1,142:100|647:1
27:0,646:1,143:700|647:1
27:0,646:1,144:250|647:1
27:0,649:1,138:1000|650:1
27:0,649:1,139:400|650:1
27:0,649:1,140:550|650:1
27:0,649:1,141:1000|650:1
27:0,649:1,142:100|650:1
27:0,649:1,143:700|650:1
27:0,649:1,144:250|650:1
27:0,658:1,138:1000|659:1
27:0,658:1,139:400|659:1
27:0,658:1,140:550|659:1
27:0,658:1,141:1000|659:1
27:0,658:1,142:100|659:1
27:0,658:1,143:700|659:1
27:0,658:1,144:250|659:1
27:0,661:1,29:1000|662:1
27:0,664:1,138:1000|665:1
27:0,664:1,139:400|665:1
27:0,664:1,140:550|665:1
27:0,664:1,141:1000|665:1
27:0,664:1,142:100|665:1
27:0,664:1,143:700|665:1
27:0,664:1,144:250|665:1
27:0,667:1,138:1000|668:1
27:0,667:1,139:400|668:1
27:0,667:1,140:550|668:1
27:0,667:1,141:1000|668:1
27:0,667:1,142:100|668:1
27:0,667:1,143:700|668:1
27:0,667:1,144:250|668:1
27:0,670:1,138:1000|671:1
27:0,670:1,139:400|671:1
27:0,670:1,140:550|671:1
27:0,670:1,141:1000|671:1
27:0,670:1,142:100|671:1
27:0,670:1,143:700|671:1
27:0,670:1,144:250|671:1
27:0,676:1,138:1000|677:1
27:0,676:1,139:400|677:1
27:0,676:1,140:550|677:1
27:0,676:1,141:1000|677:1
27:0,676:1,142:100|677:1
27:0,676:1,143:700|677:1
27:0,676:1,144:250|677:1
27:0,679:1,138:1000|680:1
27:0,679:1,139:400|680:1
27:0,679:1,140:550|680:1
27:0,679:1,141:1000|680:1
27:0,679:1,142:100|680:1
27:0,679:1,143:700|680:1
27:0,679:1,144:250|680:1
27:0,682:1,138:1000|683:1
27:0,682:1,139:400|683:1
27:0,682:1,140:550|683:1
27:0,682:1,141:1000|683:1
27:0,682:1,142:100|683:1
27:0,682:1,143:700|683:1
27:0,682:1,144:250|683:1
27:0,686:1,138:1000|687:1
27:0,686:1,139:400|687:1
27:0,686:1,140:550|687:1
27:0,686:1,141:1000|687:1
27:0,686:1,142:100|687:1
27:0,686:1,143:700|687:1
27:0,686:1,144:250|687:1
27:0,698:1,138:1000|699:1
27:0,698:1,139:400|699:1
27:0,698:1,140:550|699:1
27:0,698:1,141:1000|699:1
27:0,698:1,142:100|699:1
27:0,698:1,143:700|699:1
27:0,698:1,144:250|699:1
27:0,69:1,29:1000|70:1
27:0,701:1,138:1000|702:1
27:0,701:1,139:400|702:1
27:0,701:1,140:550|702:1
27:0,701:1,141:1000|702:1
27:0,701:1,142:100|702:1
27:0,701:1,143:700|702:1
27:0,701:1,144:250|702:1
27:0,712:1,138:1000|713:1
27:0,712:1,139:400|713:1
27:0,712:1,140:550|713:1
27:0,712:1,141:1000|713:1
27:0,712:1,142:100|713:1
27:0,712:1,143:700|713:1
27:0,712:1,144:250|713:1
27:0,721:1,138:1000|722:1
27:0,721:1,139:400|722:1
27:0,721:1,140:550|722:1
27:0,721:1,141:1000|722:1
27:0,721:1,142:100|722:1
27:0,721:1,143:700|722:1
27:0,721:1,144:250|722:1
27:0,724:1,39:1000|725:1
27:0,730:1,138:1000|731:1
27:0,730:1,139:400|731:1
27:0,730:1,140:550|731:1
27:0,730:1,141:1000|731:1
27:0,730:1,142:100|731:1
27:0,730:1,143:700|731:1
27:0,730:1,144:250|731:1
27:0,733:1,138:1000|734:1
27:0,733:1,139:400|734:1
27:0,733:1,140:550|734:1
27:0,733:1,141:1000|734:1
27:0,733:1,142:100|734:1
27:0,733:1,143:700|734:1
27:0,733:1,144:250|734:1
27:0,736:1,138:1000|737:1
27:0,736:1,139:400|737:1
27:0,736:1,140:550|737:1
27:0,736:1,141:1000|737:1
27:0,736:1,142:100|737:1
27:0,736:1,143:700|737:1
27:0,736:1,144:250|737:1
27:0,739:1,138:1000|740:1
27:0,739:1,139:400|740:1
27:0,739:1,140:550|740:1
27:0,739:1,141:1000|740:1
27:0,739:1,142:100|740:1
27:0,739:1,143:700|740:1
27:0,739:1,144:250|740:1
27:0,742:1,138:1000|743:1
27:0,742:1,139:400|743:1
27:0,742:1,140:550|743:1
27:0,742:1,141:1000|743:1
27:0,742:1,142:100|743:1
27:0,742:1,143:700|743:1
27:0,742:1,144:250|743:1
27:0,748:1,39:1000|746:1
27:0,752:1,39:1000|750:1
27:0,753:1,39:1000|754:1
27:0,759:1,138:1000|760:1
27:0,759:1,139:400|760:1
27:0,759:1,140:550|760:1
27:0,759:1,141:1000|760:1
27:0,759:1,142:100|760:1
27:0,759:1,143:700|760:1
27:0,759:1,144:250|760:1
27:0,762:1,138:1000|763:1
27:0,762:1,139:400|763:1
27:0,762:1,140:550|763:1
27:0,762:1,141:1000|763:1
27:0,762:1,142:100|763:1
27:0,762:1,143:700|763:1
27:0,762:1,144:250|763:1
27:0,765:1,138:1000|766:1
27:0,765:1,139:400|766:1
27:0,765:1,140:550|766:1
27:0,765:1,141:1000|766:1
27:0,765:1,142:100|766:1
27:0,765:1,143:700|766:1
27:0,765:1,144:250|766:1
27:0,768:1,138:1000|769:1
27:0,768:1,139:400|769:1
27:0,768:1,140:550|769:1
27:0,768:1,141:1000|769:1
27:0,768:1,142:100|769:1
27:0,768:1,143:700|769:1
27:0,768:1,144:250|769:1
27:0,771:1,138:1000|772:1
27:0,771:1,139:400|772:1
27:0,771:1,140:550|772:1
27:0,771:1,141:1000|772:1
27:0,771:1,142:100|772:1
27:0,771:1,143:700|772:1
27:0,771:1,144:250|772:1
27:0,774:1,138:1000|775:1
27:0,774:1,139:400|775:1
27:0,774:1,140:550|775:1
27:0,774:1,141:1000|775:1
27:0,774:1,142:100|775:1
27:0,774:1,143:700|775:1
27:0,774:1,144:250|775:1
27:0,777:1,138:1000|778:1
27:0,777:1,139:400|778:1
27:0,777:1,140:550|778:1
27:0,777:1,141:1000|778:1
27:0,777:1,142:100|778:1
27:0,777:1,143:700|778:1
27:0,777:1,144:250|778:1
27:0,780:1,138:1000|781:1
27:0,780:1,139:400|781:1
27:0,780:1,140:550|781:1
27:0,780:1,141:1000|781:1
27:0,780:1,142:100|781:1
27:0,780:1,143:700|781:1
27:0,780:1,144:250|781:1
27:0,783:1,138:1000|784:1
27:0,783:1,139:400|784:1
27:0,783:1,140:550|784:1
27:0,783:1,141:1000|784:1
27:0,783:1,142:100|784:1
27:0,783:1,143:700|784:1
27:0,783:1,144:250|784:1
27:0,786:1,138:1000|787:1
27:0,786:1,139:400|787:1
27:0,786:1,140:550|787:1
27:0,786:1,141:1000|787:1
27:0,786:1,142:100|787:1
27:0,786:1,143:700|787:1
27:0,786:1,144:250|787:1
27:0,789:1,138:1000|790:1
27:0,789:1,139:400|790:1
27:0,789:1,140:550|790:1
27:0,789:1,141:1000|790:1
27:0,789:1,142:100|790:1
27:0,789:1,143:700|790:1
27:0,789:1,144:250|790:1
27:0,792:1,39:1000|793:1
27:0,795:1,138:1000|796:1
27:0,795:1,139:400|796:1
27:0,795:1,140:550|796:1
27:0,795:1,141:1000|796:1
27:0,795:1,142:100|796:1
27:0,795:1,143:700|796:1
27:0,795:1,144:250|796:1
27:0,798:1,138:1000|799:1
27:0,798:1,139:400|799:1
27:0,798:1,140:550|799:1
27:0,798:1,141:1000|799:1
27:0,798:1,142:100|799:1
27:0,798:1,143:700|799:1
27:0,798:1,144:250|799:1
27:0,801:1,138:1000|802:1
27:0,801:1,139:400|802:1
27:0,801:1,140:550|802:1
27:0,801:1,141:1000|802:1
27:0,801:1,142:100|802:1
27:0,801:1,143:700|802:1
27:0,801:1,144:250|802:1
27:0,811:1,138:1000|812:1
27:0,811:1,139:400|812:1
27:0,811:1,140:550|812:1
27:0,811:1,141:1000|812:1
27:0,811:1,142:100|812:1
27:0,811:1,143:700|812:1
27:0,811:1,144:250|812:1
27:0,814:1,138:1000|815:1
27:0,814:1,139:400|815:1
27:0,814:1,140:550|815:1
27:0,814:1,141:1000|815:1
27:0,814:1,142:100|815:1
27:0,814:1,143:700|815:1
27:0,814:1,144:250|815:1
27:0,817:1,138:1000|818:1
27:0,817:1,139:400|818:1
27:0,817:1,140:550|818:1
27:0,817:1,141:1000|818:1
27:0,817:1,142:100|818:1
27:0,817:1,143:700|818:1
27:0,817:1,144:250|818:1
27:0,820:1,29:1000|821:1
27:0,823:1,138:1000|824:1
27:0,823:1,139:400|824:1
27:0,823:1,140:550|824:1
27:0,823:1,141:1000|824:1
27:0,823:1,142:100|824:1
27:0,823:1,143:700|824:1
27:0,823:1,144:250|824:1
27:0,826:1,138:1000|827:1
27:0,826:1,139:400|827:1
27:0,826:1,140:550|827:1
27:0,826:1,141:1000|827:1
27:0,826:1,142:100|827:1
27:0,826:1,143:700|827:1
27:0,826:1,144:250|827:1
27:0,829:1,138:1000|830:1
27:0,829:1,139:400|830:1
27:0,829:1,140:550|830:1
27:0,829:1,141:1000|830:1
27:0,829:1,142:100|830:1
27:0,829:1,143:700|830:1
27:0,829:1,144:250|830:1
27:0,832:1,138:1000|833:1
27:0,832:1,139:400|833:1
27:0,832:1,140:550|833:1
27:0,832:1,141:1000|833:1
27:0,832:1,142:100|833:1
27:0,832:1,143:700|833:1
27:0,832:1,144:250|833:1
27:0,835:1,138:1000|836:1
27:0,835:1,139:400|836:1
27:0,835:1,140:550|836:1
27:0,835:1,141:1000|836:1
27:0,835:1,142:100|836:1
27:0,835:1,143:700|836:1
27:0,835:1,144:250|836:1
27:0,838:1,138:1000|839:1
27:0,838:1,139:400|839:1
27:0,838:1,140:550|839:1
27:0,838:1,141:1000|839:1
27:0,838:1,142:100|839:1
27:0,838:1,143:700|839:1
27:0,838:1,144:250|839:1
27:0,843:1,138:1000|844:1
27:0,843:1,139:400|844:1
27:0,843:1,140:550|844:1
27:0,843:1,141:1000|844:1
27:0,843:1,142:100|844:1
27:0,843:1,143:700|844:1
27:0,843:1,144:250|844:1
27:0,849:1,138:1000|850:1
27:0,849:1,139:400|850:1
27:0,849:1,140:550|850:1
27:0,849:1,141:1000|850:1
27:0,849:1,142:100|850:1
27:0,849:1,143:700|850:1
27:0,849:1,144:250|850:1
27:0,852:1,138:1000|853:1
27:0,852:1,139:400|853:1
27:0,852:1,140:550|853:1
27:0,852:1,141:1000|853:1
27:0,852:1,142:100|853:1
27:0,852:1,143:700|853:1
27:0,852:1,144:250|853:1
27:0,855:1,138:1000|856:1
27:0,855:1,139:400|856:1
27:0,855:1,140:550|856:1
27:0,855:1,141:1000|856:1
27:0,855:1,142:100|856:1
27:0,855:1,143:700|856:1
27:0,855:1,144:250|856:1
27:0,858:1,138:1000|859:1
27:0,858:1,139:400|859:1
27:0,858:1,140:550|859:1
27:0,858:1,141:1000|859:1
27:0,858:1,142:100|859:1
27:0,858:1,143:700|859:1
27:0,858:1,144:250|859:1
27:0,861:1,138:1000|862:1
27:0,861:1,139:400|862:1
27:0,861:1,140:550|862:1
27:0,861:1,141:1000|862:1
27:0,861:1,142:100|862:1
27:0,861:1,143:700|862:1
27:0,861:1,144:250|862:1
27:0,864:1,138:1000|865:1
27:0,864:1,139:400|865:1
27:0,864:1,140:550|865:1
27:0,864:1,141:1000|865:1
27:0,864:1,142:100|865:1
27:0,864:1,143:700|865:1
27:0,864:1,144:250|865:1
27:0,867:1,138:1000|868:1
27:0,867:1,139:400|868:1
27:0,867:1,140:550|868:1
27:0,867:1,141:1000|868:1
27:0,867:1,142:100|868:1
27:0,867:1,143:700|868:1
27:0,867:1,144:250|868:1
27:0,870:1,138:1000|871:1
27:0,870:1,139:400|871:1
27:0,870:1,140:550|871:1
27:0,870:1,141:1000|871:1
27:0,870:1,142:100|871:1
27:0,870:1,143:700|871:1
27:0,870:1,144:250|871:1
27:0,93:1,138:1000|694:1
27:0,93:1,139:400|694:1
27:0,93:1,140:550|694:1
27:0,93:1,141:1000|694:1
27:0,93:1,142:100|694:1
27:0,93:1,143:700|694:1
27:0,93:1,144:250|694:1
27:0,97:1,138:1000|689:1
27:0,97:1,139:400|689:1
27:0,97:1,140:550|689:1
27:0,97:1,141:1000|689:1
27:0,97:1,142:100|689:1
27:0,97:1,143:700|689:1
27:0,97:1,144:250|689:1
284:1,134:850,27:0|285:1
284:1,13:0|285:1
284:1,27:0,138:1000|285:1
284:1,27:0,139:400|285:1
284:1,27:0,140:550|285:1
284:1,27:0,141:1000|285:1
284:1,27:0,142:100|285:1
284:1,27:0,143:700|285:1
284:1,27:0,144:250|285:1
287:3,585:1|586:4
290:3,880:1,29:3000|352:1,881:5,882:2000
294:2|295:1
303:1,304:1|305:2,306:1
303:1,308:1|305:2,306:1
304:1,1202:1|306:1,968:2
304:1,1203:1|306:1,968:2
304:1,1204:1|306:1,968:2
304:1,1205:1|306:1,968:2
304:1,1206:1|306:1,968:2
304:1,1207:1|306:1,968:2
304:1,1262:1|306:1,968:3
304:1,1263:1|306:1,968:3
304:1,347:1|305:2,306:1
304:1,465:1|425:3,306:1
304:1,521:1|479:3,306:1
308:1,1202:1|306:1,968:2
308:1,1203:1|306:1,968:2
308:1,1204:1|306:1,968:2
308:1,1205:1|306:1,968:2
308:1,1206:1|306:1,968:2
308:1,1207:1|306:1,968:2
308:1,1262:1|306:1,968:3
308:1,1263:1|306:1,968:3
308:1,347:1|305:2,306:1
308:1,465:1|425:3,306:1
308:1,521:1|479:3,306:1
309:1,304:1|305:2,306:1
309:1,308:1|305:2,306:1
310:1,304:1|305:2,306:1
310:1,308:1|305:2,306:1
311:1,304:1|305:2,306:1
311:1,308:1|305:2,306:1
312:1,304:1|305:2,306:1
312:1,308:1|305:2,306:1
313:1,304:1|305:2,306:1
313:1,308:1|305:2,306:1
314:1,304:1|305:2,306:1
314:1,308:1|305:2,306:1
315:1,304:1|305:2,306:1
315:1,308:1|305:2,306:1
316:1,304:1|305:2,306:1
316:1,308:1|305:2,306:1
317:1,304:1|305:2,306:1
317:1,308:1|305:2,306:1
318:1,304:1|305:2,306:1
318:1,308:1|305:2,306:1
319:1,304:1|305:2,306:1
319:1,308:1|305:2,306:1
320:1,304:1|305:2,306:1
320:1,308:1|305:2,306:1
321:1,304:1|305:2,306:1
321:1,308:1|305:2,306:1
322:1,304:1|305:2,306:1
322:1,308:1|305:2,306:1
323:1,304:1|305:2,306:1
323:1,308:1|305:2,306:1
324:1,304:1|305:2,306:1
324:1,308:1|305:2,306:1
325:1,304:1|305:2,306:1
325:1,308:1|305:2,306:1
326:1,304:1|305:2,306:1
326:1,308:1|305:2,306:1
327:1,304:1|305:2,306:1
327:1,308:1|305:2,306:1
328:1,304:1|305:2,306:1
328:1,308:1|305:2,306:1
329:1,304:1|305:2,306:1
329:1,308:1|305:2,306:1
330:1,304:1|305:2,306:1
330:1,308:1|305:2,306:1
331:1,304:1|305:2,306:1
331:1,308:1|305:2,306:1
332:1,304:1|305:2,306:1
332:1,308:1|305:2,306:1
333:1,304:1|305:2,306:1
333:1,308:1|305:2,306:1
334:1,304:1|305:2,306:1
334:1,308:1|305:2,306:1
335:1,304:1|305:2,306:1
335:1,308:1|305:2,306:1
336:1,304:1|305:2,306:1
336:1,308:1|305:2,306:1
337:1,304:1|305:2,306:1
337:1,308:1|305:2,306:1
338:1,304:1|305:2,306:1
338:1,308:1|305:2,306:1
339:1,304:1|305:2,306:1
339:1,308:1|305:2,306:1
340:1,304:1|305:2,306:1
340:1,308:1|305:2,306:1
341:1,304:1|305:2,306:1
341:1,308:1|305:2,306:1
342:1,304:1|305:2,306:1
342:1,308:1|305:2,306:1
343:1,304:1|305:2,306:1
343:1,308:1|305:2,306:1
344:1,304:1|305:2,306:1
344:1,308:1|305:2,306:1
345:1,304:1|305:2,306:1
345:1,308:1|305:2,306:1
346:1,304:1|305:2,306:1
346:1,308:1|305:2,306:1
350:1,304:2|305:4,306:1
350:1,308:2|305:4,306:1
351:1,304:2|305:4,306:1
351:1,308:2|305:4,306:1
38:10,288:5|285:4
405:0,406:1|407:1,408:2
424:1,304:1|425:3,306:1
424:1,308:1|425:3,306:1
427:1,304:1|425:3,306:1
427:1,308:1|425:3,306:1
428:1,304:1|425:3,306:1
428:1,308:1|425:3,306:1
429:1,304:1|425:3,306:1
429:1,308:1|425:3,306:1
430:1,304:1|425:3,306:1
430:1,308:1|425:3,306:1
431:1,304:1|425:3,306:1
431:1,308:1|425:3,306:1
432:1,304:1|425:3,306:1
432:1,308:1|425:3,306:1
433:1,304:1|425:3,306:1
433:1,308:1|425:3,306:1
434:1,304:1|425:3,306:1
434:1,308:1|425:3,306:1
435:1,304:1|425:3,306:1
435:1,308:1|425:3,306:1
436:1,304:1|425:3,306:1
436:1,308:1|425:3,306:1
437:1,304:1|425:3,306:1
437:1,308:1|425:3,306:1
438:1,304:1|425:3,306:1
438:1,308:1|425:3,306:1
439:1,304:1|425:3,306:1
439:1,308:1|425:3,306:1
440:1,304:1|425:3,306:1
440:1,308:1|425:3,306:1
441:1,304:1|425:3,306:1
441:1,308:1|425:3,306:1
442:1,304:1|425:3,306:1
442:1,308:1|425:3,306:1
443:1,304:1|425:3,306:1
443:1,308:1|425:3,306:1
444:1,304:1|425:3,306:1
444:1,308:1|425:3,306:1
445:1,304:1|425:3,306:1
445:1,308:1|425:3,306:1
446:1,304:1|425:3,306:1
446:1,308:1|425:3,306:1
447:1,304:1|425:3,306:1
447:1,308:1|425:3,306:1
448:1,304:1|425:3,306:1
448:1,308:1|425:3,306:1
449:1,304:1|425:3,306:1
449:1,308:1|425:3,306:1
450:1,304:1|425:3,306:1
450:1,308:1|425:3,306:1
451:1,304:1|425:3,306:1
451:1,308:1|425:3,306:1
452:1,304:1|425:3,306:1
452:1,308:1|425:3,306:1
453:1,304:1|425:3,306:1
453:1,308:1|425:3,306:1
454:1,304:1|425:3,306:1
454:1,308:1|425:3,306:1
455:1,304:1|425:3,306:1
455:1,308:1|425:3,306:1
456:1,304:1|425:3,306:1
456:1,308:1|425:3,306:1
457:1,304:1|425:3,306:1
457:1,308:1|425:3,306:1
458:1,304:1|425:3,306:1
458:1,308:1|425:3,306:1
459:1,304:1|425:3,306:1
459:1,308:1|425:3,306:1
460:1,304:1|425:3,306:1
460:1,308:1|425:3,306:1
461:1,304:1|425:3,306:1
461:1,308:1|425:3,306:1
462:1,304:1|425:3,306:1
462:1,308:1|425:3,306:1
463:1,304:1|425:3,306:1
463:1,308:1|425:3,306:1
464:1,304:1|425:3,306:1
464:1,308:1|425:3,306:1
466:1,304:2|425:6,306:1
466:1,308:2|425:6,306:1
467:1,304:2|425:6,306:1
467:1,308:2|425:6,306:1
481:1,304:1|479:3,306:1
481:1,308:1|479:3,306:1
482:1,304:1|479:3,306:1
482:1,308:1|479:3,306:1
483:1,304:1|479:3,306:1
483:1,308:1|479:3,306:1
484:1,304:1|479:3,306:1
484:1,308:1|479:3,306:1
485:1,304:1|479:3,306:1
485:1,308:1|479:3,306:1
486:1,304:1|479:3,306:1
486:1,308:1|479:3,306:1
487:1,304:1|479:3,306:1
487:1,308:1|479:3,306:1
488:1,304:1|479:3,306:1
488:1,308:1|479:3,306:1
489:1,304:1|479:3,306:1
489:1,308:1|479:3,306:1
490:1,304:1|479:3,306:1
490:1,308:1|479:3,306:1
491:1,304:1|479:3,306:1
491:1,308:1|479:3,306:1
492:1,304:1|479:3,306:1
492:1,308:1|479:3,306:1
493:1,304:1|479:3,306:1
493:1,308:1|479:3,306:1
494:1,304:1|479:3,306:1
494:1,308:1|479:3,306:1
495:1,304:1|479:3,306:1
495:1,308:1|479:3,306:1
496:1,304:1|479:3,306:1
496:1,308:1|479:3,306:1
497:1,304:1|479:3,306:1
497:1,308:1|479:3,306:1
498:1,304:1|479:3,306:1
498:1,308:1|479:3,306:1
499:1,304:1|479:3,306:1
499:1,308:1|479:3,306:1
500:1,304:1|479:3,306:1
500:1,308:1|479:3,306:1
501:1,304:1|479:3,306:1
501:1,308:1|479:3,306:1
502:1,304:1|479:3,306:1
502:1,308:1|479:3,306:1
503:1,304:1|479:3,306:1
503:1,308:1|479:3,306:1
504:1,304:1|479:3,306:1
504:1,308:1|479:3,306:1
505:1,304:1|479:3,306:1
505:1,308:1|479:3,306:1
506:1,304:1|479:3,306:1
506:1,308:1|479:3,306:1
507:1,304:1|479:3,306:1
507:1,308:1|479:3,306:1
508:1,304:1|479:3,306:1
508:1,308:1|479:3,306:1
509:1,304:1|479:3,306:1
509:1,308:1|479:3,306:1
510:1,304:1|479:3,306:1
510:1,308:1|479:3,306:1
511:1,304:1|479:3,306:1
511:1,308:1|479:3,306:1
512:1,304:1|479:3,306:1
512:1,308:1|479:3,306:1
513:1,304:1|479:3,306:1
513:1,308:1|479:3,306:1
514:1,304:1|479:3,306:1
514:1,308:1|479:3,306:1
515:1,304:1|479:3,306:1
515:1,308:1|479:3,306:1
516:1,304:1|479:3,306:1
516:1,308:1|479:3,306:1
517:1,304:1|479:3,306:1
517:1,308:1|479:3,306:1
518:1,304:1|479:3,306:1
518:1,308:1|479:3,306:1
519:1,304:1|479:3,306:1
519:1,308:1|479:3,306:1
520:1,304:1|479:3,306:1
520:1,308:1|479:3,306:1
522:1,304:2|479:6,306:1
522:1,308:2|479:6,306:1
523:1,304:2|479:6,306:1
523:1,308:2|479:6,306:1
568:1|569:1
581:1,29:2000|582:1
634:1,27:0,138:1000|635:1
634:1,27:0,139:400|635:1
634:1,27:0,140:550|635:1
634:1,27:0,141:1000|635:1
634:1,27:0,142:100|635:1
634:1,27:0,143:700|635:1
634:1,27:0,144:250|635:1
685:3,112:1|289:1000,683:1
691:11,692:2|693:12,689:1
696:11,105:2|697:12,694:1
745:1,29:1000|746:1
749:1,29:1000|750:1
7:1,27:0,138:1000|243:1
7:1,27:0,139:400|243:1
7:1,27:0,140:550|243:1
7:1,27:0,141:1000|243:1
7:1,27:0,142:100|243:1
7:1,27:0,143:700|243:1
7:1,27:0,144:250|243:1
841:1,134:850,27:0|842:1
841:1,27:0,138:1000|842:1
841:1,27:0,139:400|842:1
841:1,27:0,140:550|842:1
841:1,27:0,141:1000|842:1
841:1,27:0,142:100|842:1
841:1,27:0,143:700|842:1
841:1,27:0,144:250|842:1
873:8,170:4|874:4,875:12000,399:1
883:1,29:3000|352:1,884:3,882:2000
885:1,29:3000|365:1,292:1,882:1500
886:1,29:3000|887:1,292:1,882:2000
889:1,29:3000|348:1,292:1,882:2000
890:1,29:3000|356:1,292:1,882:1000
891:1,29:3000|302:1,358:1,882:1000
892:1,29:3000|411:1,292:1,882:1000
906:0,138:500,907:2|908:1,909:1
906:0,139:200,907:2|908:1,909:1
906:0,907:2,140:275|908:1,909:1
906:0,907:2,141:500|908:1,909:1
906:0,907:2,142:50|908:1,909:1
906:0,907:2,143:350|908:1,909:1
906:0,907:2,144:125|908:1,909:1
910:27,911:720|25:1,912:4608
919:4,13:0,920:1,921:100|623:1,923:4
919:4,1:0,920:1,921:100|623:1,922:4
91:4000,92:0,93:32|94:8000,95:17
95:1,13:0|192:1
967:1,304:1|306:1,968:2
967:1,308:1|306:1,968:2
969:1,304:1|306:1,968:2
969:1,308:1|306:1,968:2
970:1,304:1|306:1,968:2
970:1,308:1|306:1,968:2
971:1,304:1|306:1,968:2
971:1,308:1|306:1,968:2
972:1,304:1|306:1,968:2
972:1,308:1|306:1,968:2
973:1,304:1|306:1,968:2
973:1,308:1|306:1,968:2
974:1,304:1|306:1,968:2
974:1,308:1|306:1,968:2
975:1,304:1|306:1,968:2
975:1,308:1|306:1,968:2
976:1,304:1|306:1,968:2
976:1,308:1|306:1,968:2
977:1,304:1|306:1,968:2
977:1,308:1|306:1,968:2
978:1,304:1|306:1,968:2
978:1,308:1|306:1,968:2
979:1,304:1|306:1,968:2
979:1,308:1|306:1,968:2
980:1,304:1|306:1,968:2
980:1,308:1|306:1,968:2
981:1,304:1|306:1,968:2
981:1,308:1|306:1,968:2
982:1,304:1|306:1,968:2
982:1,308:1|306:1,968:2
983:1,304:1|306:1,968:2
983:1,308:1|306:1,968:2
984:1,304:1|306:1,968:2
984:1,308:1|306:1,968:2
985:1,304:1|306:1,968:2
985:1,308:1|306:1,968:2
986:1,304:1|306:1,968:2
986:1,308:1|306:1,968:2
987:1,304:1|306:1,968:2
987:1,308:1|306:1,968:2
988:1,304:1|306:1,968:2
988:1,308:1|306:1,968:2
989:1,304:1|306:1,968:2
989:1,308:1|306:1,968:2
990:1,304:1|306:1,968:2
990:1,308:1|306:1,968:2
991:1,304:1|306:1,968:2
991:1,308:1|306:1,968:2
992:1,304:1|306:1,968:2
992:1,308:1|306:1,968:2
993:1,304:1|306:1,968:2
993:1,308:1|306:1,968:2
994:1,304:1|306:1,968:2
994:1,308:1|306:1,968:2
995:1,304:1|306:1,968:2
995:1,308:1|306:1,968:2
996:1,304:1|306:1,968:2
996:1,308:1|306:1,968:2
997:1,304:1|306:1,968:2
997:1,308:1|306:1,968:2
998:1,304:1|306:1,968:2
998:1,308:1|306:1,968:2
999:1,304:1|306:1,968:2
999:1,308:1|306:1,968:2
99:2,1:0,138:1000|926:1
99:2,1:0,139:400|926:1
99:2,1:0,140:550|926:1
99:2,1:0,141:1000|926:1
99:2,1:0,142:100|926:1
99:2,1:0,143:700|926:1
99:2,1:0,144:250|926:1
]==]

local ids,items,convert,cold={},{},{},{}
local id=0
for name in names:gmatch("[^\r\n]+") do
  id=id+1
  ids[name]=id
  if name:find("@",1,true) then items[id]=true end
end
for row in melts:gmatch("[^\r\n]+") do
  local i,n,f=row:match("^(%d+) (%d+) (.+)$")
  convert[tonumber(i)]={name=f,amount=tonumber(n)}
end
for i,h in aliases:gmatch("(%d+) (%d+)") do cold[tonumber(i)]=tonumber(h) end

local function identify(x)
  local k=x.name..(x.d and "@"..string.format("%.0f",x.d) or "")
  return assert(ids[k],"Unknown stack "..k)
end
local function amount(t,k,n)
  t[k]=(t[k] or 0)+n
  int(t[k])
end
local function matches(line,ins,outs)
  local a,b=line:match("^([^|]+)|(.+)$")
  local scale,seen=nil,0
  for k,n in a:gmatch("(%d+):(%d+)") do
    k,n=tonumber(k),tonumber(n)
    local q=ins[k]
    if q then
      seen=seen+1
      if n>0 then
        if q%n~=0 or (scale and scale~=q/n) then return false end
        scale=q/n
      end
    elseif items[k] and n>0 then return false end
  end
  if not scale then return false end
  for _ in pairs(ins) do seen=seen-1 end
  if seen~=0 then return false end
  for k,n in b:gmatch("(%d+):(%d+)") do
    k,n=tonumber(k),tonumber(n)
    local q=outs[k] or 0
    if items[k] then
      for c,v in pairs(outs) do
        if cold[c]==k and c~=k then q=q+v end
      end
    end
    if q>0 then
      if n<=0 or q%n~=0 or q/n~=scale then return false end
      seen=seen+1
    end
  end
  for _ in pairs(outs) do seen=seen-1 end
  return seen==0
end

local rows,problems={},0
local function issue(n,why)
  problems=problems+1
  if opt.skip then skip(n,why) else print("Slot "..n..": "..tostring(why)) end
end
local function inspect(n)
  local p=read(n)
  if not p then return end
  assert(next(p.ins) and next(p.outs),"Empty pattern")
  local ins,outs,new,fluids={},{},{},{}
  local changed,first=false,nil
  for i=1,512 do
    local x=p.outs[i]
    if x then
      assert(i==#new+1,"Sparse outputs")
      assert(x.tag=="-","Tagged output")
      local k=identify(x)
      amount(outs,k,tonumber(x.q))
      local m=convert[k] or convert[cold[k]]
      if m then
        local q=tonumber(x.q)
        assert(q<=math.floor(9007199254740991/m.amount),"Fluid count too large")
        x={name=m.name,q=int(q*m.amount),tag="-"}
        first=first or k
        changed=true
      end
      new[i]=x
    end
  end
  if not changed then print("["..n.."] No meltable items. Unchanged.") return end
  for _,x in pairs(p.ins) do
    assert(x.tag=="-","Tagged input")
    amount(ins,identify(x),tonumber(x.q))
  end
  local found=false
  local token=","..first..":"
  local alt=cold[first] and ","..cold[first]..":"
  local i=0
  for line in recipes:gmatch("[^\r\n]+") do
    i=i+1
    if i%350==0 then os.sleep(0) end
    local out=","..line:sub(line:find("|",1,true)+1)
    if (out:find(token,1,true) or (alt and out:find(alt,1,true))) and matches(line,ins,outs) then
      found=true
      break
    end
  end
  assert(found,"No EBF match. Check items, gas, circuit and batch size.")
  local result={}
  for _,x in ipairs(new) do
    if not x.d and fluids[x.name] then
      local y=fluids[x.name]
      y.q=int(tonumber(y.q)+tonumber(x.q))
    else
      result[#result+1]=x
      if not x.d then fluids[x.name]=x end
    end
  end
  print("["..n.."] "..p.label.." -> "..describe(result))
  rows[#rows+1]={slot=n,old=p.outs,ins=p.ins,new=result}
end
local count=0
for n=opt.slot or 1,opt.slot or 512 do
  local ok,err=pcall(inspect,n)
  if not ok then
    if not opt.slot and n>1 and tostring(err):lower():find("invalid slot",1,true) then break end
    issue(n,err)
    if n==1 and not opt.slot and not opt.skip then
      local m=tostring(err):lower()
      if m:find("argument") or m:find("side") or m:find("part") then
        error("Check the Adapter. For a multipart interface supply side=0..5.")
      end
    end
  end
  count=count+1
  if n%12==0 then os.sleep(0) end
end
print("Scanned "..count.." slots.")
print(#rows.." conversions, "..problems.." unresolved.")
if cmd~="apply" or #rows==0 then summary();print("No edits.");return end
assert(opt.skip or problems==0,"No edits. Use molten apply --skip-errors to convert resolved slots.")
local function backup()
  local n=1
  local function file() return shell.resolve("molten-"..address:sub(1,8).."-"..n..".bak") end
  while fs.exists(file()) do n=n+1 end
  local path=file()
  local data=ser.serialize({format="molten291v1",addr=address,side=opt.side,rows=rows})
  local f=assert(io.open(path,"wb"));assert(f:write(data));f:close()
  f=assert(io.open(path,"rb"));assert(f:read("*a")==data,"Backup write failed");f:close()
  assert(#loadBackup(path).rows==#rows)
  print("Undo with: molten undo "..path)
end
backup()
run(rows,false)
