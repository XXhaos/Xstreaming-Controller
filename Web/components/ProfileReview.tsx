import { useState } from "react";
import { chinese, post, type Model } from "../native";

export default function ProfileReview({ proposal }: {proposal: NonNullable<Model["profileReview"]>}) {
  const { nonce, tags, stale } = proposal;
  const [picked, setPicked] = useState(() => new Set(proposal.keep));
  const [sent, setSent] = useState(false);
  const choose = (zh: string, en: string) => chinese ? zh : en;
  const submit = (cancel: boolean) => {
    if (sent) return;
    setSent(true);
    post("profileChoice", cancel ? {nonce,action:"cancel"} :
      {nonce,action:"save",keep:Array.from(picked).sort((a,b)=>a-b)});
  };
  return <section className="profile-review" role="dialog" aria-modal="true" aria-labelledby="profile-title"
    onMouseDown={e => { e.stopPropagation(); if (e.target instanceof HTMLButtonElement) e.preventDefault(); }}
    onClick={e => e.stopPropagation()}>
    <div className="profile-heading">
      <h2 id="profile-title">{choose("白名单","Whitelist")}</h2>
      <span>{choose("已保护 ","Keep ") + picked.size + " / " + tags.length}</span>
    </div>
    <p>{choose("勾选要保留的 Xbox ID。注意核对同名账号的 # 后缀。","Check profiles to keep. Compare the full # suffix for similar names.")}</p>
    {!picked.size && <p className="profile-warning">{choose("保存空名单后，退出登录将移除这台 Xbox 上的所有账号。","With an empty whitelist, removal will apply to every profile on this Xbox.")}</p>}
    {stale && <p className="profile-warning">{choose("原名单中有账号未识别到，请重新核对后保存。","Some previously protected profiles were not found. Review before saving.")}</p>}
    <div className="profile-list">
      {tags.map((tag,i) => {
        const protectedNow = picked.has(i);
        return <button type="button" key={i} data-profile-index={i} tabIndex={-1}
          role="checkbox" aria-checked={protectedNow}
          data-keep={protectedNow} disabled={sent}
          onClick={() => {
            if (sent) return;
            const next = new Set(picked);
            if (next.has(i)) next.delete(i); else next.add(i);
            setPicked(next);
          }}>
          <span className="profile-check" aria-hidden="true">{protectedNow ? "✓" : ""}</span>
          <bdi>{tag}</bdi>
          <small>{protectedNow ? choose("保留","Keep") : choose("未保护","Unprotected")}</small>
        </button>;
      })}
    </div>
    <div className="profile-actions">
      <button type="button" tabIndex={-1} data-review="cancel" disabled={sent} onClick={() => submit(true)}>{choose("取消","Cancel")}</button>
      <button type="button" tabIndex={-1} data-review="save" disabled={sent}
        onClick={() => submit(false)}>
        {choose("保存白名单","Save whitelist")}
      </button>
    </div>
  </section>;
}
