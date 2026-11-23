-- Use real exclusive files, fsync and rename. The fixture codec stands in for KOReader's JSON module.
local ffi=require("ffi")
ffi.cdef[[char *mkdtemp(char *); int rmdir(const char *);]]
local pattern="/private/tmp/kodex-drafts-XXXXXX"
local dir=ffi.new("char[?]",#pattern+1,pattern)
assert(ffi.C.mkdtemp(dir)~=nil)
dir=ffi.string(dir)
package.preload.datastorage=function()return {getSettingsDir=function()return dir end}end
package.preload.json=function()return require("string.buffer")end
package.preload["ffi/util"]=function()return {fsyncDirectory=function(path)assert(path==dir);return true end}end
local drafts=dofile("kobocodex.koplugin/drafts.lua")
local scope=string.rep("b",32)
assert(not drafts.load(scope))
local current={version=1,text="Draft",ink={width=32,height=32,version=1,strokes={{{5,6}}}}}
drafts.save(scope,current)
assert(drafts.load(scope).ink.strokes[1][1][2]==6)
local rename=os.rename
os.rename=function()return nil,"Synthetic full disk" end
assert(not pcall(drafts.save,scope,{version=1,text="Newer draft"}))
os.rename=rename
assert(drafts.load(scope).text=="Draft")
assert(not drafts.load("general"))
drafts.save(scope,{version=1,text=""})
assert(drafts.load(scope)==nil)
assert(ffi.C.rmdir(dir)==0)
print("Draft storage checks passed: atomic replacement, failed write recovery, isolation and deletion")
