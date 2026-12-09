import {createClient} from "https://esm.sh/@supabase/supabase-js@2";
const URL=Deno.env.get("SUPABASE_URL")??"",SERVICE=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")??"",TOKEN=Deno.env.get("BREVO_WEBHOOK_TOKEN")??"";
const enc=new TextEncoder(),MAX_BODY_BYTES=64*1024,reply=(b:Record<string,unknown>,s=200)=>new Response(JSON.stringify(b),{status:s,headers:{"Content-Type":"application/json","Cache-Control":"no-store"}});
function eq(a:string,b:string){const x=enc.encode(a),y=enc.encode(b);let d=x.length^y.length;for(let i=0;i<Math.max(x.length,y.length);i++)d|=(x[i]??0)^(y[i]??0);return d===0}
function tags(v:any):string[]{if(Array.isArray(v))return v.filter(x=>typeof x==="string");if(typeof v==="string"){try{const p=JSON.parse(v);if(Array.isArray(p))return p.filter(x=>typeof x==="string")}catch{}return v?[v]:[]}return []}
const map:Record<string,string>={request:"accepted",sent:"accepted",delivered:"delivered",softBounce:"soft_bounced",soft_bounce:"soft_bounced",hardBounce:"hard_bounced",hard_bounce:"hard_bounced",blocked:"blocked",invalid:"invalid_email",invalid_email:"invalid_email",deferred:"deferred",spam:"spam",error:"error",opened:"opened",proxy_open:"opened",uniqueOpened:"opened",unique_proxy_open:"opened",click:"clicked",clicked:"clicked",unsubscribed:"unsubscribed"};
function timestamp(v:any):string|null{if(v===null||v===undefined||v==="")return null;const n=Number(v);const d=Number.isFinite(n)&&n>0?new Date(n<1e12?n*1000:n):new Date(String(v));return Number.isNaN(d.getTime())?null:d.toISOString()}
async function fingerprint(v:string){const d=await crypto.subtle.digest("SHA-256",enc.encode(v));return Array.from(new Uint8Array(d)).map(x=>x.toString(16).padStart(2,"0")).join("")}
Deno.serve(async req=>{
 if(req.method!=="POST")return reply({error:"Method not allowed"},405);
 try{
  if(!URL||!SERVICE||!TOKEN)return reply({error:"Webhook service unavailable"},503);
  const m=(req.headers.get("authorization")??"").match(/^Bearer\s+(\S+)$/i);if(!m||!eq(m[1],TOKEN))return reply({error:"Unauthorized"},401);
  const contentLength=Number(req.headers.get("content-length")??"0");
  if(Number.isFinite(contentLength)&&contentLength>MAX_BODY_BYTES)return reply({error:"Request is too large"},413);
  let b:any;try{const raw=await req.text();if(new TextEncoder().encode(raw).byteLength>MAX_BODY_BYTES)return reply({error:"Request is too large"},413);b=JSON.parse(raw)}catch{return reply({error:"Invalid JSON"},400)}if(!b||typeof b!=="object"||Array.isArray(b))return reply({error:"Invalid event"},400);
  const all=[...new Set([...tags(b.tags),...tags(b.tag)])],isAnnual=all.includes("frosttech-exception-annual-review"),isMgmt=all.includes("frosttech-management-report"),isGovernance=all.includes("frosttech-governance-escalation");
  if(!isAnnual&&!isMgmt&&!isGovernance)return reply({ok:true,ignored:true});
  const event=map[String(b.event??"")],message=String(b["message-id"]??b.messageId??"").trim(),email=String(b.email??"").trim().toLowerCase();
  if(!event||!message||!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email))return reply({error:"Required event fields missing"},400);
  const at=timestamp(b.ts_event??b.ts??b.date),reason=String(b.reason??b.description??"").slice(0,1000)||null;
  const fp=await fingerprint([event,message,email,at??"",String(b.link??""),reason??""].join("|"));
  const admin=createClient(URL,SERVICE,{auth:{persistSession:false,autoRefreshToken:false}});
  const result:any={ok:true,recorded:false,matched:false};
  if(isMgmt){
   const {data:d,error}=await admin.from("ft_management_report_delivery_attempts").select("id,provider_event_at").eq("provider_message_id",message).ilike("recipient_email",email).maybeSingle();
   if(error)return reply({error:"Management delivery lookup failed"},500);
   const ins=await admin.from("ft_management_report_provider_events").upsert({delivery_attempt_id:d?.id??null,provider_message_id:message,recipient_email:email,event_type:event,event_at:at,event_reason:reason,event_fingerprint:fp},{onConflict:"event_fingerprint",ignoreDuplicates:true});
   if(ins.error)return reply({error:"Management provider event audit failed"},500);
   if(d){result.matched=true;const incoming=at?Date.parse(at):Date.now(),prior=d.provider_event_at?Date.parse(d.provider_event_at):0;if(incoming>=prior){const upd=await admin.from("ft_management_report_delivery_attempts").update({provider_delivery_status:event,provider_event_at:at??new Date().toISOString(),provider_event_reason:reason,...(event==="delivered"?{delivered_at:at??new Date().toISOString()}:{})}).eq("id",d.id);if(upd.error)return reply({error:"Management delivery update failed"},500)}}
  }
  if(isAnnual){
   const {data:d,error}=await admin.from("ft_exception_annual_review_deliveries").select("id,provider_event_at").eq("provider_message_id",message).ilike("recipient_email",email).maybeSingle();
   if(error)return reply({error:"Annual delivery lookup failed"},500);
   const ins=await admin.from("ft_exception_annual_review_provider_events").upsert({delivery_id:d?.id??null,provider_message_id:message,recipient_email:email,event_type:event,event_at:at,event_reason:reason,event_fingerprint:fp},{onConflict:"event_fingerprint",ignoreDuplicates:true});
   if(ins.error)return reply({error:"Annual provider event audit failed"},500);
   if(d){result.matched=true;const incoming=at?Date.parse(at):Date.now(),prior=d.provider_event_at?Date.parse(d.provider_event_at):0;if(incoming>=prior){const upd=await admin.from("ft_exception_annual_review_deliveries").update({provider_delivery_status:event,provider_event_at:at??new Date().toISOString(),provider_event_reason:reason,...(event==="delivered"?{delivered_at:at??new Date().toISOString()}:{})}).eq("id",d.id);if(upd.error)return reply({error:"Annual delivery update failed"},500)}}
  }
  if(isGovernance){
   const governanceEventMap:Record<string,string>={request:"accepted",sent:"accepted",delivered:"delivered",softbounce:"soft_bounced",hardbounce:"hard_bounced",blocked:"blocked",invalid:"invalid_email",deferred:"deferred",spam:"spam",error:"error",opened:"opened",proxy_open:"opened",uniqueopened:"opened",unique_proxy_open:"opened",click:"clicked",clicked:"clicked",unsubscribed:"unsubscribed"};
   const rawEvent=String(b.event??"").trim(),governanceEvent=governanceEventMap[rawEvent.toLowerCase()];
   if(!governanceEvent)return reply({error:"Unsupported governance provider event"},400);
   const {data:attempt,error:attemptError}=await admin.from("ft_governance_escalation_delivery_attempts").select("id").eq("provider_message_id",message).maybeSingle();
   if(attemptError)return reply({error:"Governance delivery attempt lookup failed"},500);
   const governanceFingerprint=await fingerprint([governanceEvent,message,email,at??"",String(b.link??""),reason??""].join("|"));
   const receipt=await admin.from("ft_governance_escalation_delivery_receipts").upsert({
    provider:"brevo",provider_message_id:message,provider_event:governanceEvent,
    recipient_email:email,provider_event_at:at,dedupe_key:governanceFingerprint,
    matched_attempt_id:attempt?.id??null,processing_status:attempt?"recorded":"unmatched",payload:b
   },{onConflict:"dedupe_key",ignoreDuplicates:true});
   if(receipt.error)return reply({error:"Governance provider event audit failed"},500);
   const reconciliation=await admin.rpc("ft_reconcile_governance_delivery_receipts",{p_limit:500});
   if(reconciliation.error)return reply({error:"Governance receipt reconciliation failed"},500);
   result.governance_recorded=true;result.governance_matched=Boolean(attempt);
   result.governance_reconciled=Array.isArray(reconciliation.data)?(reconciliation.data[0]?.reconciled_count??0):0;
  }
  result.recorded=true;return reply(result);
 }catch(e){console.error("Brevo delivery webhook error",e instanceof Error?e.message:String(e));return reply({error:"Webhook processing failed"},500)}
});