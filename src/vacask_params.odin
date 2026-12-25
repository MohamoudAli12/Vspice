// Vspice
// Copyright (C) 2026 Mohamoud Ali
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program.  If not, see <http://www.gnu.org/licenses/>.

package vspice

// The model parameters of VACASK's SPICE devices, aliases included (generated from the
// device sources of VACASK 0.3.4, devices/spice/*.va, by tools/vacask_params.py: the
// parameters that are neither instance parameters nor text, as BSIM4's version is). A
// model card's parameter that is not in its device's list is left out of the VACASK
// netlist, as ngspice leaves it out: VACASK would stop at it.

@(private = "file")
SP_DIODE_PARAMS := []string{
	"af", "bv", "bv_max", "cj", "cj0", "cjo", "cjp", "cjsw", "cta", "ctc", "ctp", "eg", "fc", "fcs", "fv_max", "gap1",
	"gap2", "ib", "ibv", "id_max", "ik", "ikf", "ikp", "ikr", "is", "isr", "isw", "js", "jsw", "jtun", "jtunsw", "keg",
	"kf", "level", "m", "mj", "mjsw", "model_area", "model_lm", "model_lp", "model_pj", "model_wm", "model_wp", "n",
	"nbv", "nr", "ns", "ntun", "nz", "pb", "pd_max", "php", "qpscale", "rs", "rsw", "tbv1", "tcv", "te_max", "tlev",
	"tlevc", "tm1", "tm2", "tnom", "tpb", "tphp", "tref", "trs", "trs1", "trs2", "tt", "ttt1", "ttt2", "tvj", "var",
	"vb", "vj", "vjsw", "vp", "vrb", "xm", "xoi", "xom", "xp", "xti", "xtitun", "xw",
}

@(private = "file")
SP_BJT_PARAMS := []string{
	"af", "bf", "br", "c2", "c4", "ccs", "cjc", "cje", "cjs", "cn", "csub", "ctc", "cte", "cts", "d", "eg", "fc",
	"gamma", "ib_max", "ibc", "ibe", "ic_max", "ik", "ikf", "ikr", "irb", "is", "isc", "ise", "iss", "itf", "kf", "mc",
	"me", "mjc", "mje", "mjs", "ms", "nc", "ne", "nf", "nk", "nkf", "nr", "ns", "pc", "pd_max", "pe", "ps", "ptf",
	"qco", "quasimod", "rb", "rbm", "rc", "rco", "re", "rth0", "subs", "tbf1", "tbf2", "tbr1", "tbr2", "te_max", "tf",
	"tikf1", "tikf2", "tikr1", "tikr2", "tirb1", "tirb2", "tis1", "tis2", "tisc1", "tisc2", "tise1", "tise2", "tiss1",
	"tiss2", "titf1", "titf2", "tlev", "tlevc", "tmjc1", "tmjc2", "tmje1", "tmje2", "tmjs1", "tmjs2", "tnc1", "tnc2",
	"tne1", "tne2", "tnf1", "tnf2", "tnom", "tnr1", "tnr2", "tns1", "tns2", "tr", "trb", "trb1", "trb2", "trc", "trc1",
	"trc2", "tre", "tre1", "tre2", "tref", "trm1", "trm2", "ttf1", "ttf2", "ttr1", "ttr2", "tvaf1", "tvaf2", "tvar1",
	"tvar2", "tvjc", "tvje", "tvjs", "type", "va", "vaf", "var", "vb", "vbc_max", "vbe_max", "vce_max", "vg", "vjc",
	"vje", "vjs", "vo", "vtf", "xcjc", "xtb", "xtf", "xti",
}

@(private = "file")
SP_JFET1_PARAMS := []string{
	"af", "b", "beta", "betatce", "bex", "cgd", "cgs", "eg", "fc", "gdsnoi", "is", "kf", "lambda", "n", "nlev", "pb",
	"rd", "rs", "tcv", "tnom", "type", "vt0", "vto", "vtotc", "xti",
}

@(private = "file")
SP_JFET2_PARAMS := []string{
	"acgam", "af", "beta", "cds", "cgd", "cgs", "delta", "fc", "hfe1", "hfe2", "hfeta", "hfg1", "hfg2", "hfgam", "ibd",
	"is", "kf", "lambda", "lfg1", "lfg2", "lfgam", "mvst", "mxi", "n", "p", "pb", "q", "rd", "rs", "taud", "taug",
	"tnom", "type", "vbd", "vbi", "ver", "vst", "vt0", "vto", "xc", "xi", "z",
}

@(private = "file")
SP_VDMOS_PARAMS := []string{
	"a", "af", "bex", "bv", "cgdmax", "cgdmin", "cgs", "cjo", "cthj", "derating", "eg", "fc", "ibv", "id_max",
	"idr_max", "is", "kf", "kp", "ksubthres", "lambda", "m", "mtriode", "mu", "n", "nbv", "pd_max", "phi", "qpscale",
	"rb", "rd", "rds", "rg", "rq", "rs", "rth_ext", "rthca", "rthjc", "subshift", "tcvth", "te_max", "texp0", "texp1",
	"theta", "tksubthres1", "tksubthres2", "tm1", "tm2", "tnom", "trb1", "trb2", "trd1", "trd2", "trg1", "trg2", "trs1",
	"trs2", "tt", "ttt1", "ttt2", "type", "vdmos", "vds_max", "vgd_max", "vgdr_max", "vgs_max", "vgsr_max", "vj", "vp",
	"vq", "vth0", "vto", "vtotc", "xti",
}

@(private = "file")
SP_MOS1_PARAMS := []string{
	"af", "cbd", "cbs", "cgbo", "cgdo", "cgso", "cj", "cjsw", "fc", "gamma", "gdsnoi", "is", "js", "kf", "kp", "lambda",
	"ld", "mj", "mjsw", "nlev", "nss", "nsub", "pb", "phi", "rd", "rs", "rsh", "tnom", "tox", "tpg", "type", "u0", "uo",
	"vt0", "vto",
}

@(private = "file")
SP_MOS2_PARAMS := []string{
	"af", "cbd", "cbs", "cgbo", "cgdo", "cgso", "cj", "cjsw", "delta", "fc", "gamma", "gdsnoi", "is", "js", "kf", "kp",
	"lambda", "ld", "mj", "mjsw", "neff", "nfs", "nlev", "nss", "nsub", "pb", "phi", "rd", "rs", "rsh", "tnom", "tox",
	"tpg", "type", "u0", "ucrit", "uexp", "uo", "vmax", "vt0", "vto", "xj",
}

@(private = "file")
SP_MOS3_PARAMS := []string{
	"af", "cbd", "cbs", "cgbo", "cgdo", "cgso", "cj", "cjsw", "delta", "delvt0", "delvto", "eta", "fc", "gamma",
	"gdsnoi", "is", "js", "kappa", "kf", "kp", "ld", "mj", "mjsw", "nfs", "nlev", "nss", "nsub", "pb", "phi", "rd",
	"rs", "rsh", "theta", "tnom", "tox", "tpg", "type", "u0", "uo", "vmax", "vt0", "vto", "wd", "xj", "xl", "xw",
}

@(private = "file")
SP_MOS6_PARAMS := []string{
	"af", "cbd", "cbs", "cgbo", "cgdo", "cgso", "cj", "cjsw", "fc", "gamma", "gamma1", "is", "js", "kc", "kf", "kv",
	"lambda", "lambda0", "lambda1", "ld", "mj", "mjsw", "nc", "nlev", "nss", "nsub", "nv", "nvth", "pb", "phi",
	"ps_mod", "rd", "rs", "rsh", "sigma", "tnom", "tox", "tpg", "type", "u0", "uo", "vt0", "vto",
}

@(private = "file")
SP_MOS9_PARAMS := []string{
	"af", "cbd", "cbs", "cgbo", "cgdo", "cgso", "cj", "cjsw", "delta", "delvt0", "delvto", "eta", "fc", "gamma", "is",
	"js", "kappa", "kf", "kp", "ld", "mj", "mjsw", "nfs", "nss", "nsub", "pb", "phi", "rd", "rs", "rsh", "theta",
	"tnom", "tox", "tpg", "type", "u0", "uo", "vmax", "vt0", "vto", "wd", "xj", "xl", "xw",
}

@(private = "file")
SP_BSIM3V3_PARAMS := []string{
	"a0", "a1", "a2", "acde", "acm", "acnqsmod", "af", "ags", "alpha0", "alpha1", "at", "b0", "b1", "beta0", "binunit",
	"calcacm", "capmod", "cdsc", "cdscb", "cdscd", "cf", "cgbo", "cgdl", "cgdo", "cgsl", "cgso", "cit", "cj", "cjsw",
	"cjswg", "ckappa", "clc", "cle", "delta", "dlc", "drout", "dsub", "dvt0", "dvt0w", "dvt1", "dvt1w", "dvt2", "dvt2w",
	"dwb", "dwc", "dwg", "ef", "elm", "em", "eta0", "etab", "gamma1", "gamma2", "hdif", "ijth", "js", "jsw", "k1", "k2",
	"k3", "k3b", "keta", "kf", "kt1", "kt1l", "kt2", "la0", "la1", "la2", "lacde", "lags", "lalpha0", "lalpha1", "lat",
	"lb0", "lb1", "lbeta0", "lcdsc", "lcdscb", "lcdscd", "lcf", "lcgdl", "lcgsl", "lcit", "lckappa", "lclc", "lcle",
	"ld", "ldelta", "ldif", "ldrout", "ldsub", "ldvt0", "ldvt0w", "ldvt1", "ldvt1w", "ldvt2", "ldvt2w", "ldwb", "ldwg",
	"lelm", "leta0", "letab", "lgamma1", "lgamma2", "lint", "lintnoi", "lk1", "lk2", "lk3", "lk3b", "lketa", "lkt1",
	"lkt1l", "lkt2", "ll", "llc", "lln", "lmax", "lmin", "lmoin", "lnch", "lnfactor", "lngate", "lnlx", "lnoff",
	"lnsub", "lpclm", "lpdiblc1", "lpdiblc2", "lpdiblcb", "lprt", "lprwb", "lprwg", "lpscbe1", "lpscbe2", "lpvag",
	"lrdsw", "lu0", "lua", "lua1", "lub", "lub1", "luc", "luc1", "lute", "lvbm", "lvbx", "lvfb", "lvfbcv", "lvoff",
	"lvoffcv", "lvsat", "lvth0", "lvtho", "lw", "lw0", "lwc", "lwl", "lwlc", "lwn", "lwr", "lxj", "lxt", "mj", "mjsw",
	"mjswg", "mobmod", "moin", "nch", "nfactor", "ngate", "nj", "nlx", "noff", "noia", "noib", "noic", "noimod",
	"nqsmod", "nsub", "pa0", "pa1", "pa2", "pacde", "pags", "palpha0", "palpha1", "paramchk", "pat", "pb", "pb0", "pb1",
	"pbeta0", "pbsw", "pbswg", "pcdsc", "pcdscb", "pcdscd", "pcf", "pcgdl", "pcgsl", "pcit", "pckappa", "pclc", "pcle",
	"pclm", "pdelta", "pdiblc1", "pdiblc2", "pdiblcb", "pdrout", "pdsub", "pdvt0", "pdvt0w", "pdvt1", "pdvt1w", "pdvt2",
	"pdvt2w", "pdwb", "pdwg", "pelm", "peta0", "petab", "pgamma1", "pgamma2", "pk1", "pk2", "pk3", "pk3b", "pketa",
	"pkt1", "pkt1l", "pkt2", "pmoin", "pnch", "pnfactor", "pngate", "pnlx", "pnoff", "pnsub", "ppclm", "ppdiblc1",
	"ppdiblc2", "ppdiblcb", "pprt", "pprwb", "pprwg", "ppscbe1", "ppscbe2", "ppvag", "prdsw", "prt", "prwb", "prwg",
	"pscbe1", "pscbe2", "pu0", "pua", "pua1", "pub", "pub1", "puc", "puc1", "pute", "pvag", "pvbm", "pvbx", "pvfb",
	"pvfbcv", "pvoff", "pvoffcv", "pvsat", "pvth0", "pvtho", "pw0", "pwr", "pxj", "pxt", "rd", "rdc", "rdsw", "rs",
	"rsc", "rsh", "tcj", "tcjsw", "tcjswg", "tnom", "tox", "toxm", "tpb", "tpbsw", "tpbswg", "type", "u0", "ua", "ua1",
	"ub", "ub1", "uc", "uc1", "ute", "vbd_max", "vbdr_max", "vbm", "vbs_max", "vbsr_max", "vbx", "vds_max", "vfb",
	"vfbcv", "vgb_max", "vgbr_max", "vgd_max", "vgdr_max", "vgs_max", "vgsr_max", "voff", "voffcv", "vsat", "vth0",
	"vtho", "w0", "wa0", "wa1", "wa2", "wacde", "wags", "walpha0", "walpha1", "wat", "wb0", "wb1", "wbeta0", "wcdsc",
	"wcdscb", "wcdscd", "wcf", "wcgdl", "wcgsl", "wcit", "wckappa", "wclc", "wcle", "wdelta", "wdrout", "wdsub",
	"wdvt0", "wdvt0w", "wdvt1", "wdvt1w", "wdvt2", "wdvt2w", "wdwb", "wdwg", "welm", "weta0", "wetab", "wgamma1",
	"wgamma2", "wint", "wk1", "wk2", "wk3", "wk3b", "wketa", "wkt1", "wkt1l", "wkt2", "wl", "wlc", "wln", "wmax",
	"wmin", "wmlt", "wmoin", "wnch", "wnfactor", "wngate", "wnlx", "wnoff", "wnsub", "wpclm", "wpdiblc1", "wpdiblc2",
	"wpdiblcb", "wprt", "wprwb", "wprwg", "wpscbe1", "wpscbe2", "wpvag", "wr", "wrdsw", "wu0", "wua", "wua1", "wub",
	"wub1", "wuc", "wuc1", "wute", "wvbm", "wvbx", "wvfb", "wvfbcv", "wvoff", "wvoffcv", "wvsat", "wvth0", "wvtho",
	"ww", "ww0", "wwc", "wwl", "wwlc", "wwn", "wwr", "wxj", "wxt", "xj", "xl", "xpart", "xt", "xti", "xw",
}

@(private = "file")
SP_BSIM4V8_PARAMS := []string{
	"a0", "a1", "a2", "acde", "acnqsmod", "ados", "af", "agidl", "agisl", "ags", "aigbacc", "aigbinv", "aigc", "aigd",
	"aigs", "aigsd", "alpha0", "alpha1", "at", "b0", "b1", "bdos", "beta0", "bg0sub", "bgidl", "bgisl", "bigbacc",
	"bigbinv", "bigc", "bigd", "bigs", "bigsd", "binunit", "bvd", "bvs", "capmod", "cdsc", "cdscb", "cdscd", "cf",
	"cgbo", "cgdl", "cgdo", "cgidl", "cgisl", "cgsl", "cgso", "cigbacc", "cigbinv", "cigc", "cigd", "cigs", "cigsd",
	"cit", "cjd", "cjs", "cjswd", "cjswgd", "cjswgs", "cjsws", "ckappad", "ckappas", "clc", "cle", "cvchargemod",
	"delta", "diomod", "dlc", "dlcig", "dlcigd", "dmcg", "dmcgt", "dmci", "dmdg", "drout", "dsub", "dtox", "dvt0",
	"dvt0w", "dvt1", "dvt1w", "dvt2", "dvt2w", "dvtp0", "dvtp1", "dvtp2", "dvtp3", "dvtp4", "dvtp5", "dwb", "dwc",
	"dwg", "dwj", "easub", "ef", "egidl", "egisl", "eigbinv", "em", "eot", "epsrgate", "epsrox", "epsrsub", "eta0",
	"etab", "eu", "fgidl", "fgisl", "fnoimod", "fprout", "gamma1", "gamma2", "gbmin", "geomod", "gidlclamp", "gidlmod",
	"idovvds", "igbmod", "igcmod", "ijthdfwd", "ijthdrev", "ijthsfwd", "ijthsrev", "jsd", "jss", "jswd", "jswgd",
	"jswgs", "jsws", "jtsd", "jtss", "jtsswd", "jtsswgd", "jtsswgs", "jtssws", "jtweff", "k1", "k2", "k2we", "k3",
	"k3b", "keta", "ketac", "kf", "kgidl", "kgisl", "kt1", "kt1l", "kt2", "ku0", "ku0we", "kvsat", "kvth0", "kvth0we",
	"la0", "la1", "la2", "lacde", "lagidl", "lagisl", "lags", "laigbacc", "laigbinv", "laigc", "laigd", "laigs",
	"laigsd", "lalpha0", "lalpha1", "lambda", "lat", "lb0", "lb1", "lbeta0", "lbgidl", "lbgisl", "lbigbacc", "lbigbinv",
	"lbigc", "lbigd", "lbigs", "lbigsd", "lc", "lcdsc", "lcdscb", "lcdscd", "lcf", "lcgdl", "lcgidl", "lcgisl", "lcgsl",
	"lcigbacc", "lcigbinv", "lcigc", "lcigd", "lcigs", "lcigsd", "lcit", "lckappad", "lckappas", "lclc", "lcle",
	"ldelta", "ldrout", "ldsub", "ldvt0", "ldvt0w", "ldvt1", "ldvt1w", "ldvt2", "ldvt2w", "ldvtp0", "ldvtp1", "ldvtp2",
	"ldvtp3", "ldvtp4", "ldvtp5", "ldwb", "ldwg", "leffeot", "legidl", "legisl", "leigbinv", "leta0", "letab", "leu",
	"lfgidl", "lfgisl", "lfprout", "lgamma1", "lgamma2", "lint", "lintnoi", "lk1", "lk2", "lk2we", "lk3", "lk3b",
	"lketa", "lketac", "lkgidl", "lkgisl", "lkt1", "lkt1l", "lkt2", "lku0", "lku0we", "lkvth0", "lkvth0we", "ll",
	"llambda", "llc", "lln", "llodku0", "llodvth", "llp", "llpe0", "llpeb", "lmax", "lmin", "lminv", "lminvcv", "lmoin",
	"lndep", "lnfactor", "lngate", "lnigbacc", "lnigbinv", "lnigc", "lnoff", "lnsd", "lnsub", "lntox", "lodeta0",
	"lodk2", "lp", "lpclm", "lpdiblc1", "lpdiblc2", "lpdiblcb", "lpdits", "lpditsd", "lpe0", "lpeb", "lphin", "lpigcd",
	"lpoxedge", "lprt", "lprwb", "lprwg", "lpscbe1", "lpscbe2", "lpvag", "lrdsw", "lrdw", "lrgidl", "lrgisl", "lrsw",
	"lteta0", "ltnfactor", "ltvfbsdoff", "ltvoff", "ltvoffcv", "lu0", "lua", "lua1", "lub", "lub1", "luc", "luc1",
	"lucs", "lucste", "lud", "lud1", "lup", "lute", "lvbm", "lvbx", "lvfb", "lvfbcv", "lvfbsdoff", "lvoff", "lvoffcv",
	"lvsat", "lvth0", "lvtho", "lvtl", "lw", "lw0", "lwc", "lwl", "lwlc", "lwn", "lwr", "lxj", "lxn", "lxrcrg1",
	"lxrcrg2", "lxt", "minv", "minvcv", "mjd", "mjs", "mjswd", "mjswgd", "mjswgs", "mjsws", "mobmod", "moin",
	"mtrlcompatmod", "mtrlmod", "ndep", "nfactor", "ngate", "ngcon", "ni0sub", "nigbacc", "nigbinv", "nigc", "njd",
	"njs", "njts", "njtsd", "njtssw", "njtsswd", "njtsswg", "njtsswgd", "noff", "noia", "noib", "noic", "nsd", "nsub",
	"ntnoi", "ntox", "pa0", "pa1", "pa2", "pacde", "pagidl", "pagisl", "pags", "paigbacc", "paigbinv", "paigc", "paigd",
	"paigs", "paigsd", "palpha0", "palpha1", "paramchk", "pat", "pb0", "pb1", "pbd", "pbeta0", "pbgidl", "pbgisl",
	"pbigbacc", "pbigbinv", "pbigc", "pbigd", "pbigs", "pbigsd", "pbs", "pbswd", "pbswgd", "pbswgs", "pbsws", "pcdsc",
	"pcdscb", "pcdscd", "pcf", "pcgdl", "pcgidl", "pcgisl", "pcgsl", "pcigbacc", "pcigbinv", "pcigc", "pcigd", "pcigs",
	"pcigsd", "pcit", "pckappad", "pckappas", "pclc", "pcle", "pclm", "pdelta", "pdiblc1", "pdiblc2", "pdiblcb",
	"pdits", "pditsd", "pditsl", "pdrout", "pdsub", "pdvt0", "pdvt0w", "pdvt1", "pdvt1w", "pdvt2", "pdvt2w", "pdvtp0",
	"pdvtp1", "pdvtp2", "pdvtp3", "pdvtp4", "pdvtp5", "pdwb", "pdwg", "pegidl", "pegisl", "peigbinv", "permod", "peta0",
	"petab", "peu", "pfgidl", "pfgisl", "pfprout", "pgamma1", "pgamma2", "phig", "phin", "pigcd", "pk1", "pk2", "pk2we",
	"pk3", "pk3b", "pketa", "pketac", "pkgidl", "pkgisl", "pkt1", "pkt1l", "pkt2", "pku0", "pku0we", "pkvth0",
	"pkvth0we", "plambda", "plp", "plpe0", "plpeb", "pminv", "pminvcv", "pmoin", "pndep", "pnfactor", "pngate",
	"pnigbacc", "pnigbinv", "pnigc", "pnoff", "pnsd", "pnsub", "pntox", "poxedge", "ppclm", "ppdiblc1", "ppdiblc2",
	"ppdiblcb", "ppdits", "ppditsd", "pphin", "ppigcd", "ppoxedge", "pprt", "pprwb", "pprwg", "ppscbe1", "ppscbe2",
	"ppvag", "prdsw", "prdw", "prgidl", "prgisl", "prsw", "prt", "prwb", "prwg", "pscbe1", "pscbe2", "pteta0",
	"ptnfactor", "ptvfbsdoff", "ptvoff", "ptvoffcv", "pu0", "pua", "pua1", "pub", "pub1", "puc", "puc1", "pucs",
	"pucste", "pud", "pud1", "pup", "pute", "pvag", "pvbm", "pvbx", "pvfb", "pvfbcv", "pvfbsdoff", "pvoff", "pvoffcv",
	"pvsat", "pvth0", "pvtho", "pvtl", "pw0", "pwr", "pxj", "pxn", "pxrcrg1", "pxrcrg2", "pxt", "rbdb", "rbdbx0",
	"rbdby0", "rbodymod", "rbpb", "rbpbx0", "rbpbxl", "rbpbxnf", "rbpbxw", "rbpby0", "rbpbyl", "rbpbynf", "rbpbyw",
	"rbpd", "rbpd0", "rbpdl", "rbpdnf", "rbpdw", "rbps", "rbps0", "rbpsl", "rbpsnf", "rbpsw", "rbsb", "rbsbx0",
	"rbsby0", "rbsdbxl", "rbsdbxnf", "rbsdbxw", "rbsdbyl", "rbsdbynf", "rbsdbyw", "rdsmod", "rdsw", "rdswmin", "rdw",
	"rdwmin", "rgatemod", "rgidl", "rgisl", "rnoia", "rnoib", "rnoic", "rsh", "rshg", "rsw", "rswmin", "saref", "sbref",
	"scref", "steta0", "stk2", "tbgasub", "tbgbsub", "tcj", "tcjsw", "tcjswg", "tempeot", "tempmod", "teta0", "tku0",
	"tnfactor", "tnjts", "tnjtsd", "tnjtssw", "tnjtsswd", "tnjtsswg", "tnjtsswgd", "tnoia", "tnoib", "tnoic", "tnoimod",
	"tnom", "toxe", "toxm", "toxp", "toxref", "tpb", "tpbsw", "tpbswg", "trnqsmod", "tvfbsdoff", "tvoff", "tvoffcv",
	"type", "u0", "ua", "ua1", "ub", "ub1", "uc", "uc1", "ucs", "ucste", "ud", "ud1", "up", "ute", "vbd_max",
	"vbdr_max", "vbm", "vbs_max", "vbsr_max", "vbx", "vddeot", "vds_max", "vfb", "vfbcv", "vfbsdoff", "vgb_max",
	"vgbr_max", "vgd_max", "vgdr_max", "vgs_max", "vgsr_max", "voff", "voffcv", "voffcvl", "voffl", "vsat", "vth0",
	"vtho", "vtl", "vtsd", "vtss", "vtsswd", "vtsswgd", "vtsswgs", "vtssws", "w0", "wa0", "wa1", "wa2", "wacde",
	"wagidl", "wagisl", "wags", "waigbacc", "waigbinv", "waigc", "waigd", "waigs", "waigsd", "walpha0", "walpha1",
	"wat", "wb0", "wb1", "wbeta0", "wbgidl", "wbgisl", "wbigbacc", "wbigbinv", "wbigc", "wbigd", "wbigs", "wbigsd",
	"wcdsc", "wcdscb", "wcdscd", "wcf", "wcgdl", "wcgidl", "wcgisl", "wcgsl", "wcigbacc", "wcigbinv", "wcigc", "wcigd",
	"wcigs", "wcigsd", "wcit", "wckappad", "wckappas", "wclc", "wcle", "wdelta", "wdrout", "wdsub", "wdvt0", "wdvt0w",
	"wdvt1", "wdvt1w", "wdvt2", "wdvt2w", "wdvtp0", "wdvtp1", "wdvtp2", "wdvtp3", "wdvtp4", "wdvtp5", "wdwb", "wdwg",
	"web", "wec", "weffeot", "wegidl", "wegisl", "weigbinv", "weta0", "wetab", "weu", "wfgidl", "wfgisl", "wfprout",
	"wgamma1", "wgamma2", "wint", "wk1", "wk2", "wk2we", "wk3", "wk3b", "wketa", "wketac", "wkgidl", "wkgisl", "wkt1",
	"wkt1l", "wkt2", "wku0", "wku0we", "wkvth0", "wkvth0we", "wl", "wlambda", "wlc", "wln", "wlod", "wlodku0",
	"wlodvth", "wlp", "wlpe0", "wlpeb", "wmax", "wmin", "wminv", "wminvcv", "wmoin", "wndep", "wnfactor", "wngate",
	"wnigbacc", "wnigbinv", "wnigc", "wnoff", "wnsd", "wnsub", "wntox", "wpclm", "wpdiblc1", "wpdiblc2", "wpdiblcb",
	"wpdits", "wpditsd", "wpemod", "wphin", "wpigcd", "wpoxedge", "wprt", "wprwb", "wprwg", "wpscbe1", "wpscbe2",
	"wpvag", "wr", "wrdsw", "wrdw", "wrgidl", "wrgisl", "wrsw", "wteta0", "wtnfactor", "wtvfbsdoff", "wtvoff",
	"wtvoffcv", "wu0", "wua", "wua1", "wub", "wub1", "wuc", "wuc1", "wucs", "wucste", "wud", "wud1", "wup", "wute",
	"wvbm", "wvbx", "wvfb", "wvfbcv", "wvfbsdoff", "wvoff", "wvoffcv", "wvsat", "wvth0", "wvtho", "wvtl", "ww", "ww0",
	"wwc", "wwl", "wwlc", "wwn", "wwr", "wxj", "wxn", "wxrcrg1", "wxrcrg2", "wxt", "xgl", "xgw", "xj", "xjbvd", "xjbvs",
	"xl", "xn", "xpart", "xrcrg1", "xrcrg2", "xt", "xtid", "xtis", "xtsd", "xtss", "xtsswd", "xtsswgd", "xtsswgs",
	"xtssws", "xw",
}

vacask_model_params :: proc(module: string) -> []string {
	switch module {
	case "sp_diode": return SP_DIODE_PARAMS
	case "sp_bjt": return SP_BJT_PARAMS
	case "sp_jfet1": return SP_JFET1_PARAMS
	case "sp_jfet2": return SP_JFET2_PARAMS
	case "sp_vdmos": return SP_VDMOS_PARAMS
	case "sp_mos1": return SP_MOS1_PARAMS
	case "sp_mos2": return SP_MOS2_PARAMS
	case "sp_mos3": return SP_MOS3_PARAMS
	case "sp_mos6": return SP_MOS6_PARAMS
	case "sp_mos9": return SP_MOS9_PARAMS
	case "sp_bsim3v3": return SP_BSIM3V3_PARAMS
	case "sp_bsim4v8": return SP_BSIM4V8_PARAMS
	}
	return nil
}
