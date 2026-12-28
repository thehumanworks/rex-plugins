local classes,sent,agents,messages={},{},{},{}
local function field(o)
 function o:insert(s) self.text=self.text..s end
 return o
end
rex={
 tui={style=function(o) return o end,field=field},fs={home_dir=function()return "/unused" end,stat=function()return {mtime=1,size=#messages}end,read=function()return "" end},
 json={decode=function()return {messages=messages}end},
 time={monotonic=function()return 100 end},on=function()end,
 invoke=function(name,args)
   if name=="agents_list" then return agents end
   if name=="agents_user_go" then return true end
   assert(name=="agents_user_send")
   sent[#sent+1]=args
   return {status="delivered"}
 end,
 block_type=function(o) classes[o.name:match("%w+$")]=o;o.on={};return o end
}
package.path="lib/?.lua;"..package.path
dofile("lib/agents_blocks.lua")
local function instance(name)
 local o=setmetatable({cache={},state={},every=function(self,_,callback) self.tick=callback end,set_title=function()end},{__index=classes[name]})
 o:create()
 if name=="list" then o:tick() end
 return o
end
for i=1,2 do
 local id=i==1 and "A" or "B"
 agents[i]={block_id=id,app="codex",label=id,session="project",state="idle",waiting=0}
 messages[i]={id="q"..id,thread=id,from=id,to="user",sent=100-i,text="need input"}
end
local list=instance('list')
list.on.paste(list,{text="answer for A"})
list.on.mouse(list,{kind="wheel",dy=1})
list:key{key="enter"}
assert(#sent==0)
local inbox=instance('inbox')
inbox:key{key="enter"}
inbox.on.paste(inbox,{text="reply to qA"})
inbox:key{key="esc"}
inbox.on.mouse(inbox,{kind="wheel",dy=1})
inbox:key{key="enter"}
inbox:key{key="enter"}
assert(#sent==0)
local wide=instance('inbox')
wide.cache.wide=true
wide.on.paste(wide,{text="reply to qA"})
wide:key{key="down"}
wide:key{key="up"}
assert(require("agents_drafts").get("t:A","qA").text~="")
wide.on.paste(wide,{text="reply to qA"})
messages[3]={id="qA2",thread="A",from="A",to="user",sent=101,text="new question"}
wide:tick()
wide:key{key="enter"}
assert(#sent==0)
print("ok")
