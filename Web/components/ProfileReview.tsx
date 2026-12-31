import { useState } from "react";
import { chinese, post, type Model } from "../native";

export default function ProfileReview({ proposal }: {proposal: NonNullable<Model["profileReview"]>}) {
  const { nonce, mode, tags, stale } = proposal;
  const [picked, setPicked] = useState(() => new Set(proposal.keep));
  const [sent, setSent] = useState(false);
  const edit = mode === "whitelist";
  const choose = (zh: string, en: string) => chinese ? zh : en;
  const count = tags.length - picked.size;
  const submit = (cancel: boolean) => {
    if (sent) return;
    setSent(true);
    post("profileChoice", cancel ? {nonce,action:"cancel"} :
      edit ? {nonce,action:"save",keep:Array.from(picked).sort((a,b)=>a-b)} : {nonce,action:"approve"});
  };
  return <section className="profile-review" role="dialog" aria-modal="true" aria-labelledby="profile-title"
    onMouseDown={e => { e.stopPropagation(); if (e.target instanceof HTMLButtonElement) e.preventDefault(); }}
    onClick={e => e.stopPropagation()}>
    <div className="profile-heading">
      <h2 id="profile-title">{edit ? choose("白名单","Whitelist") : choose("确认退出登录","Remove Xbox profiles?")}</h2>
      <span>{edit ? choose("已保护 ","Keep ") + picked.size + " / " + tags.length :
        choose("将移除 ","Remove ") + count + " / " + tags.length}</span>
    </div>
    <p>{edit ? choose("勾选要保留的 Xbox ID。注意核对同名账号的 # 后缀。","Check profiles to keep. Compare the full # suffix for similar names.") :
      choose("从这台 Xbox 移除标红的账号。下次需要重新登录，未上传的游戏进度会丢失。微软账号仍会保留。","Red profiles will be removed from this Xbox. You’ll need to sign in again. Unsynced progress will be lost. Microsoft accounts remain online.")}</p>
    {stale && <p className="profile-warning">{choose("原名单中有账号未识别到，请重新核对后保存。","Some previously protected profiles were not found. Review before saving.")}</p>}
    <div className="profile-list">
      {tags.map((tag,i) => {
        const protectedNow = picked.has(i);
        return <button type="button" key={i} data-profile-index={i} tabIndex={-1}
          role={edit ? "checkbox" : undefined} aria-checked={edit ? protectedNow : undefined}
          data-keep={protectedNow} data-remove={!edit && !protectedNow} disabled={sent || !edit}
          onClick={() => {
            if (!edit || sent) return;
            const next = new Set(picked);
            if (next.has(i)) next.delete(i); else next.add(i);
            setPicked(next);
          }}>
          <span className="profile-check" aria-hidden="true">{protectedNow ? "✓" : edit ? "" : "−"}</span>
          <bdi>{tag}</bdi>
          <small>{protectedNow ? choose("保留","Keep") : edit ? choose("未保护","Unprotected") : choose("移除","Remove")}</small>
        </button>;
      })}
    </div>
    <div className="profile-actions">
      <button type="button" tabIndex={-1} data-review="cancel" disabled={sent} onClick={() => submit(true)}>{choose("取消","Cancel")}</button>
      <button type="button" tabIndex={-1} data-review={edit ? "save" : "approve"} disabled={sent || (!edit && !count)}
        onClick={() => submit(false)}>
        {edit ? choose("保存白名单","Save whitelist") : choose("确认移除 " + count + " 个账号","Remove " + count + " profiles")}
      </button>
    </div>
  </section>;
}
