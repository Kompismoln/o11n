{ lib }:
let
  groupsOf = part: if part == "" then [ ] else lib.splitString ":" part;

  hextet = group: builtins.match "[0-9a-fA-F]{1,4}" group != null;

  # Fact: lib.splitString keeps a third part where "::" occurs twice, and splits ":::" into "::" and ":".
  wellFormed =
    address:
    let
      halves = lib.splitString "::" address;
      groups = lib.concatMap groupsOf halves;
    in
    builtins.match "[0-9a-fA-F:]+" address != null
    && lib.all hextet groups
    && (
      if lib.length halves == 1 then
        lib.length groups == 8
      else
        lib.length halves == 2 && lib.length groups <= 7 && !(lib.hasInfix ":::" address)
    );

  # Fact: RFC 5952's form is the one `ip`, the logs and ssh's known_hosts have an address in.
  canonical =
    address:
    let
      halves = lib.splitString "::" address;
      left = groupsOf (lib.head halves);
      right = if lib.length halves == 2 then groupsOf (lib.last halves) else [ ];
      groups = map (group: lib.toLower (lib.toHexString (lib.fromHexString group))) (
        left ++ lib.replicate (8 - lib.length left - lib.length right) "0" ++ right
      );
      zeros =
        lib.findFirst ({ start, length }: lib.all (group: group == "0") (lib.sublist start length groups))
          null
          (
            lib.concatMap (length: map (start: { inherit start length; }) (lib.range 0 (8 - length))) (
              lib.reverseList (lib.range 2 8)
            )
          );
      join = lib.concatStringsSep ":";
    in
    if zeros == null then
      join groups
    else
      join (lib.take zeros.start groups) + "::" + join (lib.drop (zeros.start + zeros.length) groups);

  isCanonical = address: wellFormed address && canonical address == address;

  cidr =
    pattern: lengths:
    lib.types.addCheck lib.types.str (
      value:
      let
        parts = builtins.match pattern value;
      in
      parts != null && lib.elem (lib.last parts) lengths && isCanonical (lib.head parts)
    );
in
{
  inherit canonical;

  types = {
    host = lib.types.addCheck lib.types.str isCanonical // {
      description = "ipv6 address, as RFC 5952 writes it";
    };
    subnet =
      cidr "(.*)/([0-9]+)" [
        "64"
        "128"
      ]
      // {
        description = "ipv6 subnet, as RFC 5952 writes it, /64 or /128";
      };
    subnetBracketed =
      cidr "\\[(.*)]/([0-9]+)" [
        "64"
        "128"
      ]
      // {
        description = "ipv6 subnet in square brackets, as RFC 5952 writes it, /64 or /128";
      };
  };
}
